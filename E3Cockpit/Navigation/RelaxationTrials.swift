import Foundation

final class RelaxationTrials {
    private struct Key: Hashable {
        let stops: [StopNode]
        let mode: RideMode?
        let start: Date?
        let credit: Double?

        func hash(into hasher: inout Hasher) {
            hasher.combine(mode)
            hasher.combine(start)
            hasher.combine(credit)
            for stop in stops {
                hasher.combine(stop.id)
                hasher.combine(stop.coordinate.latitude)
                hasher.combine(stop.coordinate.longitude)
                hasher.combine(stop.preferredRackID)
                hasher.combine(stop.dwellDuration)
            }
        }
    }

    private let planner: any MultiStopPlanning
    private let limit: Int
    private var distinct = Set<Key>()
    private var recent: [Key: PlanEvaluation] = [:]

    init(planner: any MultiStopPlanning, limit: Int) {
        self.planner = planner
        self.limit = limit
    }

    func evaluate(_ frame: PlanningFrame) async throws -> PlanEvaluation {
        try Task.checkCancellation()
        let key = Key(stops: frame.intent.stops, mode: frame.intent.energy.mode.value,
                      start: frame.intent.requestedStart.value, credit: frame.prechargeWh?.value)
        if let existing = recent[key] { return existing }
        if !distinct.contains(key) {
            guard distinct.count < limit else { throw PlanningSearchError.incomplete }
            distinct.insert(key)
        }
        let result = try await planner.evaluate(frame)
        try Task.checkCancellation()
        // Keep canonical keys for the trial budget without retaining every full itinerary.
        if recent.count == 512 { recent.removeAll(keepingCapacity: true) }
        recent[key] = result
        return result
    }

    func verify(_ pending: RelaxationCandidate, ranks: [Int], baseline: PlanEvaluation,
                original: PlanningFrame) async throws -> TrialResult {
        var candidate = pending
        let selected = candidate.mode.map { PlanningEvidence().value($0) }
        var frame = original.replacing(stops: candidate.stops, mode: selected)
        var result = try await evaluate(frame)

        if ranks.contains(1) {
            guard !result.occupiedConflict, let latest = result.latestDeparture else { return .rejected }
            let intent = frame.intent
            guard latest.hasFreshPlanningValue, intent.requestedStart.hasFreshPlanningValue,
                  intent.earliestStart.hasFreshPlanningValue,
                  let until = latest.value, let requested = intent.requestedStart.value,
                  let earliest = intent.earliestStart.value else { return .unknown([]) }
            let seconds = ceil(requested.timeIntervalSince(until))
            guard seconds > 0 else { return .rejected }
            let date = requested.addingTimeInterval(-seconds)
            guard date >= max(frame.now, earliest) else { return .rejected }
            let start = PlanningEvidence([latest.provenance, intent.requestedStart.provenance,
                                          intent.earliestStart.provenance]).value(date)
            candidate.add(.leaveEarlier(start), rank: 1, magnitude: seconds)
            frame = frame.replacing(start: start)
            result = try await evaluate(frame)
        }

        if result.feasibility.status == .infeasible,
           !ranks.contains(6) || result.feasibility.affectedConstraints.contains(where: { $0 != .reserve }) {
            return .rejected
        }
        let substitutions = candidate.edits[5, default: []]
        if !substitutions.isEmpty {
            guard let mode = frame.intent.energy.mode.value else {
                return .unknown(prefix(candidate, before: 5))
            }
            var distances: [Double] = []
            for edit in substitutions {
                guard case .venue(let id, let replacement) = edit,
                      let originalStop = original.intent.stops.first(where: { $0.id == id }),
                      let index = frame.intent.stops.firstIndex(where: { $0.id == id }) else {
                    throw NavigationFailure.invalidInput
                }
                var prior = frame.intent.stops
                prior[index].coordinate = originalStop.coordinate
                prior[index].title = originalStop.title
                prior[index].placeID = originalStop.placeID
                prior[index].preferredRackID = originalStop.preferredRackID
                let counterfactual = try await evaluate(frame.replacing(stops: prior))
                let adjacent = frame.intent.stops.dropFirst(index).prefix(2).map(\.id)
                guard let before = meters(counterfactual, at: adjacent), let after = meters(result, at: adjacent),
                      let oldRack = counterfactual.accessByStop[id]?.rack else {
                    // A changed venue without evidence of the required directional saving cannot qualify.
                    return .unknown(prefix(candidate, before: 5))
                }
                guard after < before else { return .rejected }
                do {
                    let leg = try frame.costs.access(from: oldRack, to: replacement, mode: mode).rideMeters
                    try validatePlanningNumber(leg.value)
                    guard leg.hasFreshPlanningValue, let relocation = leg.value else {
                        return .unknown(prefix(candidate, before: 5))
                    }
                    distances.append(relocation)
                } catch NavigationFailure.noRoute {
                    return .rejected
                } catch NavigationFailure.offline {
                    return .unknown(prefix(candidate, before: 5))
                }
            }
            candidate.magnitudes[5] = distances
        }

        if ranks.contains(6) {
            do {
                guard let charge = try ChargeWindowCalculator.proposal(frame, evaluation: result),
                      let added = charge.addedWh.value else { return .rejected }
                candidate.add(.precharge(charge), rank: 6, magnitude: added)
                frame = frame.replacing(credit: charge.addedWh)
            } catch PlanningSearchError.incomplete {
                return .unknown(prefix(candidate, before: 6))
            }
            result = try await evaluate(frame)
        }
        switch result.feasibility.status {
        case .infeasible: return .rejected
        case .undetermined: return .unknown(candidate.magnitude)
        case .feasible: break
        }
        guard let metrics = PlanMetrics(result) else { return .unknown(candidate.magnitude) }
        let baselineElapsed = baseline.finish.value.flatMap { finish in
            baseline.plan.departure.value.map { finish.timeIntervalSince($0) }
        }
        let elapsed = PlanningEvidence([baseline.finish.provenance, baseline.plan.departure.provenance,
                                        result.finish.provenance, result.plan.departure.provenance])
            .value(baselineElapsed.map { metrics.seconds - $0 })
        let wh = PlanningEvidence([baseline.plan.totalEnergyWh.provenance, result.plan.totalEnergyWh.provenance])
            .value(baseline.plan.totalEnergyWh.value.map { metrics.wh - $0 })
        let fix = PlanFix(baseRevision: original.revision, edits: candidate.orderedEdits,
                          verified: result, elapsedDeltaSeconds: elapsed, energyDeltaWh: wh)
        return .verified(RankedFix(fix: fix, magnitude: candidate.magnitude, metrics: metrics,
                                  keys: candidate.orderedKeys))
    }

    private func prefix(_ candidate: RelaxationCandidate, before rank: Int) -> [Double] {
        (1..<rank).flatMap { candidate.magnitudes[$0, default: []].sorted() }
    }

    private func meters(_ result: PlanEvaluation, at ids: [UUID]) -> Double? {
        var meters = 0.0
        for id in ids {
            guard let distance = result.accessByStop[id]?.rideMeters,
                  distance.hasFreshPlanningValue, let value = distance.value else { return nil }
            meters += value
        }
        return meters.isFinite ? meters : nil
    }
}
