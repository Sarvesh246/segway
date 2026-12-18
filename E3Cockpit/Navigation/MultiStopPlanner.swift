import Foundation

struct PlanEvaluation: Sendable {
    let revision: UUID
    let plan: MultiStopPlan
    let feasibility: FeasibilityResult
    let latestDeparture: P3<Date>?
    let latestStartByStop: [UUID: P3<Date>]
    let accessByStop: [UUID: AccessCost]
    let remainingWh: [UUID: P3<Double>]
    let finish: P3<Date>
    var latestWheelRoll: P3<Date>? = nil
    var occupiedConflict = false
}

struct ProgressAnchor: Sendable {
    let revision: UUID
    let completed: [MultiStopPlan.Visit]
    /// The suffix already describes the outstanding part of the current stage, at the fresh snap.
    let remaining: PlanningFrame
}

protocol MultiStopPlanning: Sendable {
    func evaluate(_ frame: PlanningFrame) async throws -> PlanEvaluation
    func optimize(_ frame: PlanningFrame) async throws -> PlanEvaluation
    func resume(_ anchor: ProgressAnchor) async throws -> PlanEvaluation
}

struct MultiStopPlanner: MultiStopPlanning {
    func evaluate(_ frame: PlanningFrame, learning: (any EnergyLearning)?) async throws -> PlanEvaluation {
        try await evaluate(applying(learning, to: frame))
    }

    func optimize(_ input: PlanningFrame, learning: (any EnergyLearning)?) async throws -> PlanEvaluation {
        try await optimize(applying(learning, to: input))
    }

    private func applying(_ learning: (any EnergyLearning)?, to frame: PlanningFrame) -> PlanningFrame {
        guard let learning else { return frame }
        let learnedCapacity = learning.usableCapacityWh(at: frame.now)
        let e = frame.intent.energy
        let usable = learnedCapacity.value.map { $0.isFinite && $0 > 0 } == true ? learnedCapacity : e.usableWh
        let energy = EnergyInputs(mode: e.mode, recovery: e.recovery, massKg: e.massKg,
                                  usableWh: usable, chargePercent: e.chargePercent,
                                  reservePercent: e.reservePercent, rates: e.rates)
        let intent = TripIntent(id: frame.intent.id, origin: frame.intent.origin,
                                earliestStart: frame.intent.earliestStart,
                                requestedStart: frame.intent.requestedStart,
                                stops: frame.intent.stops, rules: frame.intent.rules,
                                energy: energy, supply: frame.intent.supply)
        let costs: any LocalCosts = frame.intent.origin.value.map {
            LearnedLocalCosts(base: frame.costs, learning: learning, origin: $0)
        } ?? frame.costs
        return PlanningFrame(revision: frame.revision, now: frame.now, intent: intent,
                             costs: costs, prechargeWh: frame.prechargeWh)
    }

    func evaluate(_ frame: PlanningFrame) async throws -> PlanEvaluation {
        try Task.checkCancellation()
        let intent = frame.intent
        let origin = try validate(frame)
        let battery = try PlanningBattery(intent.energy, credit: frame.prechargeWh)
        let requested = intent.requestedStart
        let startEvidence = PlanningEvidence([requested.provenance, intent.earliestStart.provenance])
        let start = startEvidence.value(requested.value)
        let earliest = intent.earliestStart.value.map { max(frame.now, $0) }
        if start.hasFreshPlanningValue, let requested = start.value, let earliest, requested < earliest {
            throw NavigationFailure.invalidInput
        }
        let local = try accesses(frame)
        let routeEvidence = PlanningEvidence([intent.origin.provenance, intent.energy.mode.provenance])
        let bounds = try PlanPasses.backward(local.visits, route: routeEvidence)
        let forward = try PlanPasses.forward(local.visits, start: start, battery: battery,
                                             origin: intent.origin, mode: intent.energy.mode)
        let missed = (bounds.conflicts.map { FeasibilityResult.Constraint.deadline(stopID: $0) }
                      + forward.constraints + local.failures).reduce(into: [FeasibilityResult.Constraint]()) {
            if !$0.contains($1) { $0.append($1) }
        }
        let checked = forward.fresh && !local.visits.isEmpty && frame.costs.completeCoverage
        let status: FeasibilityResult.Status = missed.isEmpty ? (checked ? .feasible : .undetermined) : .infeasible
        let plan = MultiStopPlan(id: intent.id, origin: origin, visits: forward.visits, departure: start,
                                 totalEnergyWh: forward.total)
        let result = FeasibilityResult(status: status, affectedConstraints: missed,
                                       minimumSoCPercent: forward.minimum)
        var evaluation = PlanEvaluation(revision: frame.revision, plan: plan, feasibility: result,
                                        latestDeparture: bounds.first, latestStartByStop: bounds.byStop,
                                        accessByStop: local.access, remainingWh: forward.remaining, finish: forward.finish,
                                        occupiedConflict: !bounds.conflicts.isEmpty)
        if let prep = local.visits.first?.rule.prep, let latest = bounds.first {
            evaluation.latestWheelRoll = try PlanPasses.advance(latest, prep)
        }
        return evaluation
    }

    func optimize(_ input: PlanningFrame) async throws -> PlanEvaluation {
        let frame = input.memoizingAccess()
        let baseline = try await evaluate(frame)
        guard baseline.feasibility.status != .undetermined else { return baseline }
        var best: PlanEvaluation?
        try await FlexibleOrders(frame.intent.stops).enumerate(limit: 40_320) { stops in
            guard stops != frame.intent.stops else { return }
            let candidate = try await evaluate(frame.replacing(stops: stops))
            guard candidate.feasibility.status == .feasible else { return }
            if baseline.feasibility.status == .feasible {
                guard let lhs = PlanMetrics(candidate), let rhs = PlanMetrics(baseline),
                      lhs.seconds <= rhs.seconds, lhs.wh <= rhs.wh,
                      lhs.seconds < rhs.seconds || lhs.wh < rhs.wh else { return }
            }
            if best.flatMap(PlanMetrics.init).map({ existing in
                PlanMetrics(candidate).map { $0 < existing } ?? false
            }) ?? true { best = candidate }
        }
        return best ?? baseline
    }

    func resume(_ anchor: ProgressAnchor) async throws -> PlanEvaluation {
        try Task.checkCancellation()
        let ids = Set(anchor.completed.map(\.id))
        guard ids.count == anchor.completed.count,
              ids.isDisjoint(with: anchor.remaining.intent.stops.map(\.id)) else {
            throw NavigationFailure.invalidInput
        }
        let pending = try await evaluate(anchor.remaining)
        try Task.checkCancellation()
        var plan = pending.plan
        plan.visits = anchor.completed + plan.visits
        return PlanEvaluation(revision: pending.revision, plan: plan, feasibility: pending.feasibility,
                              latestDeparture: pending.latestDeparture, latestStartByStop: pending.latestStartByStop,
                              accessByStop: pending.accessByStop, remainingWh: pending.remainingWh,
                              finish: pending.finish, latestWheelRoll: pending.latestWheelRoll,
                              occupiedConflict: pending.occupiedConflict)
    }

    private func accesses(_ frame: PlanningFrame) throws -> (
        visits: [PlanningVisit], access: [UUID: AccessCost], failures: [FeasibilityResult.Constraint]
    ) {
        var visits: [PlanningVisit] = []
        var accessByID: [UUID: AccessCost] = [:]
        var failures: [FeasibilityResult.Constraint] = []
        var previous: RackTarget?
        let fresh = frame.intent.origin.hasFreshPlanningValue && frame.intent.energy.mode.hasFreshPlanningValue
        var canContinue = frame.intent.energy.mode.value != nil
        for (index, stop) in frame.intent.stops.enumerated() {
            try Task.checkCancellation()
            guard let rule = frame.intent.rules[stop.id] else { throw NavigationFailure.invalidInput }
            var access: AccessCost?
            if canContinue, let mode = frame.intent.energy.mode.value {
                do {
                    let cost = try frame.costs.access(from: previous, to: stop, mode: mode)
                    try validate(cost)
                    accessByID[stop.id] = cost
                    previous = cost.rack
                    access = cost
                } catch NavigationFailure.noRoute {
                    if fresh && frame.costs.completeCoverage { failures.append(.route(stopID: stop.id)) }
                    canContinue = false
                } catch NavigationFailure.offline {
                    canContinue = false
                }
            }
            visits.append(PlanningVisit(stop: stop, rule: rule, access: access,
                                        terminal: index == frame.intent.stops.count - 1))
        }
        return (visits, accessByID, failures)
    }

    private func validate(_ frame: PlanningFrame) throws -> GeoCoordinate {
        let intent = frame.intent
        try validatePlanningDate(frame.now)
        try validatePlanningDate(intent.earliestStart.value)
        try validatePlanningDate(intent.requestedStart.value)
        let ids = Set(intent.stops.map(\.id))
        guard let origin = intent.origin.value, origin.isValid, ids.count == intent.stops.count,
              ids == Set(intent.rules.keys) else { throw NavigationFailure.invalidInput }
        for stop in intent.stops {
            guard let rule = intent.rules[stop.id], stop.coordinate.isValid else { throw NavigationFailure.invalidInput }
            try validatePlanningNumber(stop.dwellDuration)
            try validatePlanningNumber(rule.prep.value)
            try validatePlanningNumber(rule.lock.value)
            try validatePlanningNumber(rule.minimumDwell.value, in: 0...stop.dwellDuration)
            try validatePlanningDate(rule.deadline?.value)
            try validatePlanningDate(rule.occupiedUntil?.value)
            switch stop.timing {
            case .fixedDeadline(let deadline):
                try validatePlanningDate(deadline)
                guard let bound = rule.deadline, bound.value.map({ $0 == deadline }) ?? true,
                      rule.optionalPriority == nil, rule.substitutes.isEmpty,
                      rule.minimumDwell.value.map({ $0 == stop.dwellDuration }) ?? true else {
                    throw NavigationFailure.invalidInput
                }
            case .flexibleErrand:
                guard rule.deadline == nil else { throw NavigationFailure.invalidInput }
            }
        }
        return origin
    }

    private func validate(_ access: AccessCost) throws {
        guard access.rack.coordinate.isValid else { throw NavigationFailure.invalidInput }
        for value in [access.rideMeters, access.rideSeconds, access.walkIn, access.walkBack, access.wh] {
            try validatePlanningNumber(value.value)
        }
    }
}

struct PlanMetrics: Comparable {
    let seconds, wh: Double
    let ids: [String]

    init?(_ evaluation: PlanEvaluation) {
        guard let start = evaluation.plan.departure.value, let finish = evaluation.finish.value,
              let wh = evaluation.plan.totalEnergyWh.value else { return nil }
        seconds = finish.timeIntervalSince(start)
        self.wh = wh
        ids = evaluation.plan.visits.map { $0.id.uuidString }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.seconds != rhs.seconds { return lhs.seconds < rhs.seconds }
        if lhs.wh != rhs.wh { return lhs.wh < rhs.wh }
        return lhs.ids.lexicographicallyPrecedes(rhs.ids)
    }
}
