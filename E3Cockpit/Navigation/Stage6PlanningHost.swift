import Foundation
import Observation
@MainActor
@Observable
final class Stage6PlanningHost {
    private let reachability: any ReachabilityComputing
    private let planner: any MultiStopPlanning
    private let solver: any FeasibilitySolving
    private let detourPlacesKey: String?
    private var activeStops: [StopNode] = []
    private var activeMode: RideMode?
    private var activeStart: Date?
    private var prechargeWh: P3<Double>?
    private var hasLaunched = false
    private(set) var isRecalculating = false
    private(set) var lastDetourError: String?
    init(
        reachability: any ReachabilityComputing = ReachabilityEngine(),
        planner: any MultiStopPlanning = MultiStopPlanner(),
        solver: any FeasibilitySolving = FeasibilitySolver(),
        detourPlacesKey: String? = nil
    ) {
        self.reachability = reachability
        self.planner = planner
        self.solver = solver
        self.detourPlacesKey = detourPlacesKey
    }

    func launchIfNeeded(
        ride: CockpitRide, templates: [TripTemplate],
        profile: IntelligenceProfile?, apiKey: String?
    ) async {
        ride.planning.templates = templates
        guard ride.planning.recalculate == nil || !hasLaunched else { return }
        hasLaunched = true
        wireCallbacks(ride: ride, profile: profile)
        if ride.planning.result == nil, let initial = templates.first(where: \.isPreferred) ?? templates.first {
            activeStops = initial.stops
            activeMode = initial.preferredRideMode
            await recalculateAll(ride: ride, originOverride: initial.origin, profile: profile)
        } else {
            await refreshReachability(ride: ride, profile: profile)
        }
    }

    func searchDetours(
        category: DetourCategory, ride: CockpitRide,
        profile: IntelligenceProfile?, apiKey: String?
    ) async {
        lastDetourError = nil
        let resolvedKey = apiKey ?? detourPlacesKey
        let engine = DetourEngine(
            planner: planner,
            places: GoogleDetourPlacesClient(key: resolvedKey)
        )
        let frame = buildFrame(ride: ride, stops: activeStops, profile: profile)
        do {
            let candidates = try await engine.findDetours(in: frame, query: DetourQuery(category: category))
            let usableWh = EnergyPredictor.resolvedCapacityWh(learned: profile?.usableCapacityWh).value ?? EnergyPredictor.priorCapacityWh
            let options: [TripMapSnapshot.Option] = candidates.map { candidate in
                let savings = candidate.addedEnergyWh.map { -(($0 / max(1, usableWh)) * 100) }
                let band = candidate.addedDuration.map { dt -> ClosedRange<Double> in
                    let mins = max(1, (dt / 60).rounded())
                    return mins...(mins + 2)
                }
                return TripMapSnapshot.Option(
                    candidate: candidate, isRack: false,
                    batterySavingsPercent: savings, durationBandMinutes: band
                )
            }
            if options.isEmpty { lastDetourError = "No matching stops along this route." }
            for mode in ReachMode.allCases {
                var snap = ride.planning.maps[mode] ?? TripMapSnapshot()
                snap.options = options
                ride.planning.maps[mode] = snap
            }
        } catch {
            lastDetourError = (error as? NavigationFailure)?.riderMessage ?? "Couldn’t find a detour. Check your route and connection."
        }
    }

    func insertDetour(_ candidate: DetourCandidate, ride: CockpitRide, profile: IntelligenceProfile?) async {
        activeStops = candidate.proposedPlan.visits.map(\.stop)
        await recalculateAll(ride: ride, profile: profile)
    }

    private func wireCallbacks(ride: CockpitRide, profile: IntelligenceProfile?) {
        ride.planning.recalculate = { [weak self, weak ride] request in
            guard let self, let ride else { return }
            Task { @MainActor in await self.handle(request, ride: ride, profile: profile) }
        }
    }

    private func handle(_ request: TripPlanning.Request, ride: CockpitRide, profile: IntelligenceProfile?) async {
        var originOverride: GeoCoordinate?
        switch request {
        case .load(let template):
            activeStops = template.stops
            activeMode = template.preferredRideMode
            activeStart = nil
            prechargeWh = nil
            originOverride = template.origin
        case .reorder(let stops):
            activeStops = stops
        case .apply(let proposal):
            apply(proposal.change, ride: ride, profile: profile)
        }
        await recalculateAll(ride: ride, originOverride: originOverride, profile: profile)
    }

    private func apply(_ change: RelaxationProposal.Change, ride: CockpitRide, profile: IntelligenceProfile?) {
        switch change {
        case .changeRideMode(let mode):
            activeMode = mode
        case .removeFlexibleStop(let id):
            activeStops.removeAll { $0.id == id }
        case .departEarlier(let date):
            if let value = date.value { activeStart = value }
        case .shiftDeadline(let id, let suggested):
            if let idx = activeStops.firstIndex(where: { $0.id == id }), let date = suggested.value {
                activeStops[idx].timing = .fixedDeadline(date)
            }
        case .chargeBeforeDeparture(let targetPercent):
            // The target is the finishing level, so only the difference from today's charge is added.
            let capacity = EnergyPredictor.resolvedCapacityWh(learned: profile?.usableCapacityWh).value
                ?? EnergyPredictor.priorCapacityWh
            if let pct = targetPercent.value, let current = ride.data.telemetry.stateOfChargePercent.value {
                prechargeWh = .estimated(max(0, min(100, pct) - current) / 100 * capacity, confidence: 0.7, sampleCount: 0)
            }
        }
    }

    func recalculateAll(ride: CockpitRide, originOverride: GeoCoordinate? = nil, profile: IntelligenceProfile?) async {
        isRecalculating = true
        defer { isRecalculating = false }
        let frame = buildFrame(ride: ride, stops: activeStops, originOverride: originOverride, profile: profile)
        if !activeStops.isEmpty {
            do {
                let eval = try await planner.optimize(frame)
                var proposals: [RelaxationProposal] = []
                var gains: [UUID: ProvenancedValue<Double>] = [:]
                if eval.feasibility.status == .infeasible, case .suggestion(let fix) = try await solver.solve(frame) {
                    proposals = mapProposals(from: fix, usableWh: frame.intent.energy.usableWh.value ?? EnergyPredictor.priorCapacityWh, gains: &gains)
                }
                var feasibility = eval.feasibility
                feasibility.relaxationProposals = proposals
                let dwell = Dictionary(eval.plan.visits.map {
                    ($0.id, P3<TimeInterval>.estimated($0.stop.dwellDuration, confidence: 0.7, sampleCount: 0))
                }, uniquingKeysWith: { first, _ in first })
                ride.planning.result = PlannerResult(
                    plan: eval.plan, feasibility: feasibility, maximumDwell: dwell, returnGains: gains
                )
            } catch {
                ride.planning.result = nil
            }
        }
        await refreshReachability(ride: ride, originOverride: originOverride, profile: profile)
    }

    func refreshReachability(ride: CockpitRide, originOverride: GeoCoordinate? = nil, profile: IntelligenceProfile?) async {
        let frame = buildFrame(ride: ride, stops: activeStops, originOverride: originOverride, profile: profile)
        for mode in ReachMode.allCases {
            guard frame.intent.energy.chargePercent.value != nil,
                  let bands = try? await reachability.bands(frame, mode: mode, minimumReserve: frame.intent.energy.reservePercent) else {
                ride.planning.maps[mode]?.bands = nil
                continue
            }
            var snap = ride.planning.maps[mode] ?? TripMapSnapshot()
            let origin = frame.intent.origin.value ?? ride.trackingCamera.target
            snap.bands = TripMapSnapshot.Bands(
                conservative: envelope(bands.conservative, origin: origin),
                realistic: envelope(bands.realistic, origin: origin),
                optimistic: envelope(bands.optimistic, origin: origin)
            )
            ride.planning.maps[mode] = snap
        }
    }

    private func envelope(_ contour: EnergyContour, origin: GeoCoordinate) -> ReachabilityEnvelope {
        ReachabilityEnvelope(
            origin: origin,
            boundary: contour.polygons.map { $0.first?.shell ?? [] },
            maximumDistanceMiles: contour.maximumDistanceMiles,
            energyBudgetWh: contour.budgetWh,
            reserveSoCPercent: contour.reservePercent
        )
    }

    private func mapProposals(
        from fix: PlanFix, usableWh: Double, gains: inout [UUID: ProvenancedValue<Double>]
    ) -> [RelaxationProposal] {
        fix.edits.compactMap { edit -> RelaxationProposal? in
            switch edit {
            case .mode(let mode):
                let p = RelaxationProposal(change: .changeRideMode(mode), reason: "Switch to \(mode.rawValue) mode", revisedPlan: fix.verified.plan)
                gains[p.id] = fix.energyDeltaWh.map { -($0 / max(1, usableWh)) * 100 }
                return p
            case .drop(let id):
                let title = activeStops.first(where: { $0.id == id })?.title ?? "flexible stop"
                let p = RelaxationProposal(change: .removeFlexibleStop(stopID: id), reason: "Skip \(title)", revisedPlan: fix.verified.plan)
                gains[p.id] = fix.energyDeltaWh.map { -($0 / max(1, usableWh)) * 100 }
                return p
            case .leaveEarlier(let date):
                return RelaxationProposal(change: .departEarlier(date), reason: "Depart earlier", revisedPlan: fix.verified.plan)
            case .precharge(let window):
                return RelaxationProposal(change: .chargeBeforeDeparture(targetSoCPercent: window.targetPercent), reason: "Pre-charge before departure", revisedPlan: fix.verified.plan)
            default:
                return nil
            }
        }
    }

    private func buildFrame(
        ride: CockpitRide, stops: [StopNode], originOverride: GeoCoordinate? = nil, profile: IntelligenceProfile?
    ) -> PlanningFrame {
        let now = Date.now
        let originCoord = originOverride ?? ride.camera.value?.target ?? ride.trackingCamera.target
        let originProv: P3<GeoCoordinate> = ride.camera.value.map { _ in ride.camera.map(\.target) }
            ?? .estimated(originCoord, confidence: 0.5, sampleCount: 0)
        let baselines = profile?.energyBaselines ?? EnergyBaselines()
        let mode = activeMode.map { P3<RideMode>.estimated($0, confidence: 1, sampleCount: 0) }
            ?? ride.data.telemetry.rideMode.displayed(connected: ride.data.connected)
        let resolvedMode: P3<RideMode> = mode.value != nil ? mode : .estimated(.drive, confidence: 0.5, sampleCount: 0)
        let soc = ride.data.telemetry.stateOfChargePercent.displayed(connected: ride.data.connected)
        let resolvedSoC: P3<Double> = soc.live == nil ? .unavailable(reason: "Connect for battery level") : soc
        let reserve = ride.data.reserve.value != nil ? ride.data.reserve
            : EnergyPredictor.resolvedReservePercent(profile: profile, recentRecords: [])
        let usable = EnergyPredictor.resolvedCapacityWh(learned: profile?.usableCapacityWh)
        let energy = EnergyInputs(
            mode: resolvedMode, recovery: .estimated(.medium, confidence: 0.5, sampleCount: 0),
            massKg: .estimated(95, confidence: 0.5, sampleCount: 0),
            usableWh: usable, chargePercent: resolvedSoC, reservePercent: reserve, rates: baselines
        )
        let zero = P3<TimeInterval>.estimated(0, confidence: 1, sampleCount: 0)
        let rules = Dictionary(stops.map { stop in
            let deadline: P3<Date>? = if case .fixedDeadline(let d) = stop.timing {
                .estimated(d, confidence: 1, sampleCount: 0)
            } else { nil }
            return (stop.id, VisitRule(
                deadline: deadline, occupiedUntil: nil, prep: zero, lock: zero,
                minimumDwell: .estimated(stop.dwellDuration, confidence: 1, sampleCount: 0),
                optionalPriority: nil, substitutes: []
            ))
        }, uniquingKeysWith: { first, _ in first })
        let start = P3<Date>.estimated(max(now, activeStart ?? now), confidence: 1, sampleCount: 0)
        let intent = TripIntent(
            id: UUID(), origin: originProv, earliestStart: start, requestedStart: start,
            stops: stops, rules: rules, energy: energy, supply: nil
        )
        let costs = ItineraryLocalCosts(origin: originCoord, stops: stops, baselines: baselines)
        return PlanningFrame(revision: UUID(), now: now, intent: intent, costs: costs, prechargeWh: prechargeWh)
    }
}
