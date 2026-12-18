import Foundation
import SwiftData

extension CopilotToolHandlers {
    func calculateRoutes(_ args: CalculateRoutesArgs) -> CalculateRoutesResult {
        let o = GeoCoordinate(latitude: args.origin.latitude, longitude: args.origin.longitude)
        let d = GeoCoordinate(latitude: args.destination.latitude, longitude: args.destination.longitude)
        let miles = max(0.05, (o.distance(to: d) * 1.25) / EnergyPredictor.metersPerMile)
        let mode: RideMode = args.optimization == "least_energy" ? .eco : (args.optimization == "fastest" ? .sport : .drive)
        let snap = currentSnapshot()
        let speed = etaModel.effectiveSpeedMPH(
            mode: mode,
            modeBaselineMPH: snap.modeSpeeds[mode] ?? PersonalETAModel.priorModeSpeed(for: mode),
            segmentSpeedMPH: .estimated(0, confidence: 0, sampleCount: 0)
        )
        let sec = (miles / (speed.value ?? 15.0)) * 3_600.0
        let wh = miles * (snap.baselines[mode].value ?? 15.0)
        let id = "route-\(UUID().uuidString.prefix(8))"
        cachedRoutes[id] = CachedRoute(origin: o, destination: d, distanceMiles: miles, mode: mode)
        return CalculateRoutesResult(routes: [RouteOptionDTO(
            routeID: id, distanceMiles: miles,
            durationSeconds: ProvenancedDTO(from: .estimated(sec, confidence: 0.7, sampleCount: 1)),
            energyWh: ProvenancedDTO(from: .estimated(wh, confidence: 0.7, sampleCount: 1))
        )])
    }

    func estimateTripMetrics(_ args: EstimateTripMetricsArgs) -> EstimateTripMetricsResult? {
        guard let route = cachedRoutes[args.route_id] else { return nil }
        let mode = args.mode.flatMap(RideMode.init(rawValue:)) ?? route.mode
        let snap = currentSnapshot()
        let dep = args.departure_time ?? Date()
        let mph = snap.modeSpeeds[mode]?.value ?? EnergyPredictor.speedMPH(for: mode)
        let sec = (route.distanceMiles / mph) * 3_600.0
        let wh = route.distanceMiles * (snap.baselines[mode].value ?? 15.0)
        let cap = snap.usableCapacityWh.value ?? EnergyPredictor.priorCapacityWh
        let charge = ride.data.telemetry.stateOfChargePercent.displayed(connected: ride.data.connected)
        let arrival: P3<Double> = charge.value.map { soc in
            let remaining = max(0, soc - (wh / cap) * 100.0)
            if case .stale(let date) = charge.provenance { return .stale(remaining, lastMeasured: date) }
            return .estimated(remaining, confidence: 0.7, sampleCount: 1)
        } ?? .unavailable(reason: "Battery level unavailable")
        return EstimateTripMetricsResult(
            routeID: args.route_id,
            arrivalTime: ProvenancedDTO(from: .estimated(dep.addingTimeInterval(sec), confidence: 0.7, sampleCount: 1)),
            energyWh: ProvenancedDTO(from: .estimated(wh, confidence: 0.7, sampleCount: 1)),
            arrivalSoCPercent: ProvenancedDTO(from: arrival)
        )
    }

    func evaluateMultiStop(_ args: EvaluateMultiStopArgs) async throws -> MultiStopFeasibilityResult {
        let now = Date()
        let snap = currentSnapshot(at: now)
        let stops = makeStops(from: args.stops)
        guard let origin = await currentOrigin() else {
            let missing = "Current location is unavailable."
            return MultiStopFeasibilityResult(
                status: FeasibilityResult.Status.undetermined.rawValue,
                departureTime: ProvenancedDTO(from: .unavailable(reason: missing)),
                totalEnergyWh: ProvenancedDTO(from: .unavailable(reason: missing)),
                minimumSoCPercent: ProvenancedDTO(from: .unavailable(reason: missing)),
                failureReasons: [missing]
            )
        }
        let eval = try await runPlanner(stops: stops, origin: origin, startSoC: args.start_soc, minReserve: args.min_reserve, snap: snap, now: now)
        return MultiStopFeasibilityResult(
            status: eval.feasibility.status.rawValue,
            departureTime: ProvenancedDTO(from: eval.plan.departure),
            totalEnergyWh: ProvenancedDTO(from: eval.plan.totalEnergyWh),
            minimumSoCPercent: ProvenancedDTO(from: eval.feasibility.minimumSoCPercent),
            failureReasons: eval.feasibility.affectedConstraints.map { String(describing: $0) }
        )
    }

    func getDatebookSchedule(_ args: GetDatebookScheduleArgs) -> DatebookScheduleResult {
        let events = (datebookSync?.resolvedEvents.map(\.event) ?? []).filter { ev in
            guard let s = ev.start.value else { return false }
            return s >= args.start_date && s <= args.end_date
        }
        let tasks = (datebookSync?.tasks ?? []).filter { task in
            guard let d = task.dueAt.value else { return true }
            return d >= args.start_date && d <= args.end_date
        }
        // An empty list must not read as "nothing scheduled" when no calendar service is connected.
        return DatebookScheduleResult(events: events, tasks: tasks,
                                      note: datebookSync == nil ? "Datebook isn’t connected." : nil)
    }

    func searchLocationMemory(_ args: SearchLocationMemoryArgs) -> SearchLocationMemoryResult {
        let records = (try? modelContext?.fetch(FetchDescriptor<TripRecord>())) ?? []
        let q = args.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cutoff: Date = switch args.time_window {
        case "7d": Date().addingTimeInterval(-7 * 86_400)
        case "30d": Date().addingTimeInterval(-30 * 86_400)
        case "90d": Date().addingTimeInterval(-90 * 86_400)
        default: .distantPast
        }
        let matches = records.filter { $0.rideStartedAt >= cutoff }.flatMap { r in
            r.visitedPlaceIDs.filter { q.isEmpty || $0.lowercased().contains(q) }
                .map { LocationMemoryMatchDTO(placeID: $0, visitedAt: r.rideStartedAt, rideID: r.id) }
        }
        return SearchLocationMemoryResult(matches: matches)
    }

    func getRiderPreferences() -> RiderPreferencesResult {
        let profile = (try? modelContext?.fetch(FetchDescriptor<IntelligenceProfile>()))?.first
        let templates = ((try? modelContext?.fetch(FetchDescriptor<TripTemplate>())) ?? []).filter(\.isPreferred)
        return RiderPreferencesResult(
            tradeOffWeights: profile?.tradeOffWeights ?? TripTradeOffWeights(),
            adaptiveReserve: profile?.adaptiveReserve ?? AdaptiveReserveParameters(),
            preferredTemplateNames: templates.map(\.name),
            routineNames: profile?.routines.map(\.name) ?? []
        )
    }

    func findCrossDayErrandMatches(_ args: FindCrossDayErrandsArgs) async -> FindCrossDayErrandsResult {
        let now = Date()
        guard let origin = await currentOrigin() else { return FindCrossDayErrandsResult(matches: []) }
        let tasks = (datebookSync?.tasks ?? []).filter { !$0.isCompleted }.map { ErrandCandidate(task: $0, coordinate: origin) }
        let events = datebookSync?.resolvedEvents ?? []
        let pairings = await errandOptimizer.optimize(
            tasks: tasks, dailySchedules: [(day: now, events: events)],
            origin: .estimated(origin, confidence: 0.5, sampleCount: 1),
            chargePercent: ride.data.telemetry.stateOfChargePercent.displayed(connected: ride.data.connected),
            learning: currentSnapshot(at: now), now: now
        )
        let recID = "errands-\(UUID().uuidString.prefix(6))"
        explanations[recID] = ExplainRecommendationResult(
            recommendationID: recID, rationale: "Selected lowest marginal Wh pairing honoring task deadlines.",
            factors: pairings.map(\.summaryText)
        )
        return FindCrossDayErrandsResult(matches: pairings.prefix(max(1, args.days_ahead ?? 5)).map {
            CrossDayErrandMatchDTO(taskTitle: $0.task.title, day: $0.day, anchorLabel: $0.anchorLabel,
                                   extraWh: ProvenancedDTO(from: $0.extraWh), summaryText: $0.summaryText)
        })
    }

    func explainRecommendation(_ args: ExplainRecommendationArgs) -> ExplainRecommendationResult? {
        explanations[args.recommendation_id]
    }

    func proposeItinerary(_ args: ProposeItineraryArgs) async throws -> ProposeItineraryResult {
        let now = Date()
        let snap = currentSnapshot(at: now)
        let stops = makeStops(from: args.stops)
        let title = args.template_name ?? (stops.first?.title ?? "Proposed Trip")
        let card: ProposedItineraryCard
        if let origin = await currentOrigin() {
            let eval = try await runPlanner(stops: stops, origin: origin, startSoC: nil, minReserve: nil, snap: snap, now: now)
            card = ProposedItineraryCard(title: title, plan: eval.plan, feasibility: eval.feasibility)
        } else {
            // No location: record the intent without inventing a route or energy figures.
            guard let first = stops.first else { throw CopilotDataError.locationUnavailable }
            let missing = "Current location is unavailable."
            card = ProposedItineraryCard(
                title: title,
                plan: MultiStopPlan(origin: first.coordinate, visits: [],
                                    departure: .unavailable(reason: missing),
                                    totalEnergyWh: .unavailable(reason: missing)),
                feasibility: FeasibilityResult(status: .undetermined,
                                               minimumSoCPercent: .unavailable(reason: missing))
            )
        }
        lastProposedItinerary = card
        let recID = card.id.uuidString
        explanations[recID] = ExplainRecommendationResult(
            recommendationID: recID,
            rationale: "Evaluated via MultiStopPlanner with personal energy baselines and reserve floor.",
            factors: ["status=\(card.feasibility.status.rawValue)", "stops=\(stops.count)"]
        )
        return ProposeItineraryResult(
            recommendationID: recID, title: title, status: card.feasibility.status.rawValue,
            departureTime: ProvenancedDTO(from: card.plan.departure),
            totalEnergyWh: ProvenancedDTO(from: card.plan.totalEnergyWh)
        )
    }

    private func makeStops(from dtos: [StopInputDTO]) -> [StopNode] {
        dtos.map { s in
            StopNode(title: s.title, coordinate: GeoCoordinate(latitude: s.coordinate.latitude, longitude: s.coordinate.longitude),
                     timing: s.deadline.map(StopNode.Timing.fixedDeadline) ?? .flexibleErrand,
                     dwellDuration: s.dwellSeconds ?? 600, preferredRackID: s.preferredRackID)
        }
    }

    private func runPlanner(stops: [StopNode], origin: GeoCoordinate, startSoC: Double?, minReserve: Double?, snap: LearningSnapshot, now: Date) async throws -> PlanEvaluation {
        var rules: [UUID: VisitRule] = [:]
        for stop in stops {
            let dl: P3<Date>? = if case .fixedDeadline(let d) = stop.timing { .measured(d, at: now) } else { nil }
            rules[stop.id] = VisitRule(deadline: dl, occupiedUntil: nil, prep: snap.prepOverhead,
                                       lock: .estimated(45, confidence: 0, sampleCount: 0),
                                       minimumDwell: .measured(stop.dwellDuration, at: now),
                                       optionalPriority: dl == nil ? 1 : nil, substitutes: [])
        }
        let adapter = IntelligenceSnapshotAdapter(snapshot: snap)
        let soc = startSoC.map { P3<Double>.measured($0, at: now) } ?? ride.data.telemetry.stateOfChargePercent.displayed(connected: ride.data.connected)
        let reserve = minReserve.map { P3<Double>.estimated($0, confidence: 1, sampleCount: 1) } ?? snap.adaptiveReservePercent
        // Only the telemetry mode is a reading; recovery and rider mass are assumptions.
        let live = ride.data.telemetry.rideMode.displayed(connected: ride.data.connected)
        let mode: P3<RideMode> = live.value != nil ? live : .estimated(.drive, confidence: 0, sampleCount: 0)
        let energy = adapter.energyInputs(mode: mode, recovery: .estimated(.medium, confidence: 0, sampleCount: 0),
                                          massKg: .estimated(85, confidence: 0, sampleCount: 0),
                                          chargePercent: soc, fallbackReservePercent: reserve)
        let intent = TripIntent(id: UUID(), origin: .estimated(origin, confidence: 0.5, sampleCount: 1), earliestStart: .measured(now, at: now),
                                requestedStart: .estimated(now, confidence: 0, sampleCount: 0),
                                stops: stops, rules: rules, energy: energy, supply: nil)
        let costs = ItineraryLocalCosts(origin: origin, stops: stops, baselines: snap.baselines)
        return try await planner.evaluate(PlanningFrame(revision: UUID(), now: now, intent: intent, costs: costs), learning: adapter)
    }
}
