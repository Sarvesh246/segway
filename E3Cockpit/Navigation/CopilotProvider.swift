import Foundation
import SwiftData

@MainActor
final class CopilotProvider {
    enum Intent {
        case range, food, classes, parking, errands

        init?(_ text: String) {
            let query = text.lowercased()
            func has(_ pattern: String) -> Bool {
                query.range(of: "\\b(?:" + pattern + ")\\b", options: .regularExpression) != nil
            }
            if has("how far|range|miles left|km left|distance left") { self = .range }
            else if has("park|parked|parking") { self = .parking }
            else if has("class|classes|lecture|lectures") { self = .classes }
            else if has("errand|errands|reminder|reminders") { self = .errands }
            else if has("eat|food|lunch|dinner|restaurant|restaurants") { self = .food }
            else { return nil }
        }
    }

    weak var ride: CockpitRide?
    let context: ModelContext
    let parking: ParkingRepository
    let sources: any TripSourcing
    let guidance: RouteGuidance
    private let conditions: RouteConditions?
    /// Answers free-form questions when the rider has saved a Gemini key.
    var mobility: MobilityCopilotService?
    var routes: [UUID: [TripEngine.Stage]] = [:]
    var declined: Set<String> = []
    private var seeded = false

    init(ride: CockpitRide, context: ModelContext, sources: any TripSourcing = TripSources(),
         location: any TripPositioning = TripLocation(), conditions: RouteConditions? = nil,
         roadControlFetcher: any RoadControlFetching = OverpassRoadControlClient()) {
        self.conditions = conditions
        self.sources = sources
        self.ride = ride
        self.context = context
        parking = ParkingRepository(container: context.container)
        guidance = RouteGuidance(ride: ride, location: location, roadControlFetcher: roadControlFetcher)
        // Used only when the rider taps Reroute; directions are never re-bought automatically.
        guidance.replanHandler = { [sources] here, stage in
            guard let path = try? await sources.path(from: here, to: stage.rack, walking: false) else { return nil }
            return TripEngine.Stage(stop: stage.stop, rackID: stage.rackID, rackName: stage.rackName,
                                    rack: stage.rack, ride: path, walk: stage.walk, back: stage.back,
                                    endsAt: stage.endsAt)
        }
    }

    func connect() {
        guard let ride else { return }
        ride.copilot.respond = { [weak self] prompt in
            guard let self, let ride = self.ride else { throw CancellationError() }
            // With a key, Gemini reads the whole sentence in context. The on-phone rules only cover
            // having no key or no connection, and only for unmistakable commands.
            guard let mobility = self.mobility, mobility.hasKey else {
                return try await self.offline(prompt)
            }
            do {
                return try await mobility.ask(prompt, ride: ride)
            } catch {
                try Task.checkCancellation()
                var local = try await self.offline(prompt)
                let reason = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
                let prefix = reason.isEmpty
                    ? "Gemini didn’t respond, so this is the on-phone answer. "
                    : "Gemini didn’t respond (\(reason)), so this is the on-phone answer. "
                local.message.text = local.message.text.isEmpty ? "" : prefix + local.message.text
                return local
            }
        }
        ride.copilot.onReset = { [weak self] in self?.mobility?.reset() }
        ride.copilot.habits = CopilotHabitStore()
        ride.copilot.onDecline = { [weak self] card in
            self?.routes[card.id] = nil
            if let place = card.plan.visits.first?.stop.placeID { self?.declined.insert(place) }
        }
        ride.planning.startCycling = { [weak self] origin, stages in
            guard let self, let ride = self.ride, !ride.data.moving, ride.showPosition,
                  let first = stages.first, let inputs = try? self.battery(ride) else {
                return "Stop and try starting the route again."
            }
            guard let here = ride.camera.live?.target, here.distance(to: origin) < 100 else {
                return "Your location changed. Get a new route from your current position."
            }
            let result = TripEngine.solve(title: first.stop.title, origin: origin, stages: stages,
                                          battery: inputs, now: .now, startNow: true)
            if result.card.feasibility.status == .infeasible && !inputs.source.isStale {
                return "This route would use your battery reserve. Charge first or choose a closer destination."
            }
            self.guidance.start(
                result.card.plan, stages: stages, native: !MapsState.shared.usesGoogle,
                usableCapacityWh: inputs.capacity.value ?? EnergyPredictor.priorCapacityWh,
                capacityProvenance: inputs.capacity.provenance
            )
            return nil
        }
        ride.planning.start = { [weak self] candidate, mode in
            guard let self, let ride = self.ride, !ride.data.moving, mode == .roundTrip,
                  let stages = self.routes[candidate.proposedPlan.id], let battery = try? self.battery(ride)
            else { return false }
            let current = TripEngine.solve(title: candidate.stop.title, origin: candidate.proposedPlan.origin,
                                           stages: stages, battery: battery, now: .now, startNow: true)
            guard current.card.feasibility.status != .infeasible else { return false }
            self.guidance.start(
                current.card.plan, stages: stages,
                usableCapacityWh: battery.capacity.value ?? EnergyPredictor.priorCapacityWh,
                capacityProvenance: battery.capacity.provenance
            )
            return true
        }
    }

    private func offline(_ prompt: String) async throws -> CopilotEntry {
        if let mobility, let ride, !ride.data.moving, let intents = CopilotCommandParser.parse(prompt) {
            return await mobility.handleLocally(intents, query: prompt)
        }
        return try await reply(prompt)
    }

    func battery(_ ride: CockpitRide) throws -> TripEngine.Battery {
        let profile = try context.fetch(FetchDescriptor<IntelligenceProfile>()).first ?? IntelligenceProfile()
        let records = (try? context.fetch(FetchDescriptor<TripRecord>(sortBy: [SortDescriptor(\.rideStartedAt, order: .reverse)]))) ?? []
        let data = ride.data
        let reserve = data.reserve.value != nil ? data.reserve
            : EnergyPredictor.resolvedReservePercent(profile: profile, recentRecords: records)
        return .init(charge: data.telemetry.stateOfChargePercent.displayed(connected: data.connected),
                     mode: data.telemetry.rideMode.displayed(connected: data.connected),
                     capacity: EnergyPredictor.resolvedCapacityWh(learned: profile.usableCapacityWh),
                     rates: profile.energyBaselines, reserve: reserve)
    }

    func reply(_ text: String) async throws -> CopilotEntry {
        guard let ride, !ride.data.moving else { throw CancellationError() }
        guard let intent = Intent(text) else {
            return answer("I can lock or power your scooter, show a full report, navigate somewhere or open any screen. Add a Gemini key in Settings for open-ended questions.")
        }
        do {
            if intent == .range { return try localRange(ride) }
            if intent != .parking { try sources.checkConfiguration() }
            if !seeded {
                do {
                    _ = try parking.importBundledSeed()
                    seeded = true
                } catch {
                    if intent != .parking, try parking.racks().isEmpty { throw error }
                }
            }
            if intent == .parking { return try lastParking(ride) }
            let origin = try await guidance.location.origin()
            guard !ride.data.moving else { throw CancellationError() }
            let selection = try await destinations(intent, origin: origin)
            let stages = try await route(selection.items, origin: origin)
            guard !ride.data.moving else { throw CancellationError() }
            var inputs = try battery(ride)
            if let conditions {
                inputs.conditions = await conditions.factor(for: .joining(stages.map(\.ride)), battery: inputs)
            }
            let result = TripEngine.solve(title: selection.title, origin: origin, stages: stages,
                                          battery: inputs, now: .now)
            routes[result.card.id] = stages
            return proposal(selection.summary, solution: result, stages: stages, inputs: inputs)
        } catch let reason as TripSources.Missing {
            return answer(reason.message)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return answer("Couldn’t finish this lookup. " + error.localizedDescription)
        }
    }

    private func answer(_ text: String) -> CopilotEntry {
        .init(message: .init(role: .assistant, text: text, createdAt: .now))
    }

    private func localRange(_ ride: CockpitRide) throws -> CopilotEntry {
        let inputs = try battery(ride)
        let bands = EnergyPredictor.rangeBands(
            charge: inputs.charge, reserve: inputs.reserve, capacity: inputs.capacity,
            whPerMile: inputs.rate, mode: inputs.mode
        )
        guard let value = bands.value, let reserve = inputs.reserve.value else {
            var entry = answer("I need your scooter on to read the battery and work out your range.")
            if ride.canOfferWake { entry.action = .wakeScooter; entry.followUp = "What is my range?" }
            return entry
        }
        let staleNote = bands.provenance.isStale ? " Based on your last known charge." : ""
        let text = String(
            format: "Estimated range: %.1f mi typical (%.1f conservative – %.1f optimistic) above a %.0f%% reserve.%@",
            value.realistic, value.conservative, value.optimistic, reserve, staleNote
        )
        return answer(text)
    }

    private func lastParking(_ ride: CockpitRide) throws -> CopilotEntry {
        var saved = ride.data.parking
        let records = try context.fetch(FetchDescriptor<TripRecord>(sortBy: [SortDescriptor(\.rideStartedAt, order: .reverse)]))
        if let record = records.first(where: { $0.parkingSpotID != nil }),
           let id = record.parkingSpotID, let rack = try? parking.rack(id: id),
           saved == nil || record.rideStartedAt > (saved?.parkedAt.value ?? .distantFuture) {
            saved = ParkedCardItem(id: rack.id, title: rack.name ?? rack.nearbyBuildingKey ?? "Saved bike rack",
                coordinate: rack.coordinate, source: rack.source, parkedAt: .unavailable(reason: "Parking time unknown"),
                isLocked: .unavailable(reason: "Lock state unknown"), walkDuration: record.walkDuration)
        }
        guard let saved else { return answer("No saved parking spot was found in your ride history.") }
        var entry = answer("Last saved parking spot · " + saved.title)
        entry.parking = saved
        return entry
    }

    private func route(_ items: [Destination], origin: GeoCoordinate) async throws -> [TripEngine.Stage] {
        var stages: [TripEngine.Stage] = []
        var point = origin
        for item in items {
            guard ride?.data.moving == false else { throw CancellationError() }
            let rack = item.rack
            let cycle = try await sources.path(from: point, to: rack.coordinate, walking: false)
            let walk = try await sources.path(from: rack.coordinate, to: item.stop.coordinate, walking: true)
            let back = try await sources.path(from: item.stop.coordinate, to: rack.coordinate, walking: true)
            stages.append(.init(stop: item.stop, rackID: rack.id, rackName: rack.name ?? "Bike rack near \(item.stop.title)",
                                rack: rack.coordinate, ride: cycle, walk: walk, back: back, endsAt: item.end))
            point = rack.coordinate
        }
        let home = StopNode(title: "Return to start", coordinate: origin)
        let cycle = try await sources.path(from: point, to: origin, walking: false)
        stages.append(.init(stop: home, rackID: nil, rackName: home.title, rack: origin,
                            ride: cycle, walk: nil, back: nil))
        return stages
    }

    private func proposal(_ summary: String, solution: TripEngine.Solution, stages: [TripEngine.Stage],
                          inputs: TripEngine.Battery) -> CopilotEntry {
        let card = solution.card
        guard let first = stages.first, let last = stages.last, let final = card.plan.visits.last,
              let walk = first.walk, let back = stages.dropLast().last?.back else {
            return answer("No complete route available.")
        }
        var text = summary + " Google Maps cycling and walking routes are in beta. Check local access."
        if card.feasibility.affectedConstraints.contains(.reserve) { text += " Battery reserve would be breached." }
        if card.feasibility.affectedConstraints.contains(where: { if case .deadline = $0 { true } else { false } }) {
            text += " At least one deadline would be missed."
        } else if solution.latest.value != nil { text += " The estimated route fits the deadlines." }
        if card.feasibility.status == .undetermined { text += " Battery reserve is unverified. Check charge before riding." }
        let details = CopilotTripDetails(rackName: first.rackName, rack: first.rack,
            outboundRide: TripEngine.estimate(first.ride.seconds), outboundWalk: TripEngine.estimate(walk.seconds),
            returnRide: TripEngine.estimate(last.ride.seconds), returnWalk: TripEngine.estimate(back.seconds),
            dwell: TripEngine.estimate(first.stop.dwellDuration), returnCharge: final.remainingSoCPercent,
            reserve: inputs.reserve, latestDeparture: solution.latest)
        return .init(message: .init(role: .assistant, text: text, createdAt: .now, itinerary: card),
                     scooterSource: inputs.source, details: details)
    }
}
