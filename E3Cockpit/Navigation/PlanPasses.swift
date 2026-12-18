import Foundation

struct PlanningVisit {
    let stop: StopNode
    let rule: VisitRule
    let access: AccessCost?
    let terminal: Bool

    var approach: P3<Double> {
        sum([rule.prep, access?.rideSeconds, rule.lock, access?.walkIn])
    }

    var walkBack: P3<Double> {
        terminal ? PlanningEvidence().value(0) : sum([access?.walkBack])
    }

    private func sum(_ parts: [P3<Double>?]) -> P3<Double> {
        let values = parts.compactMap { $0 }
        let evidence = PlanningEvidence(values.map(\.provenance))
        let numbers = values.compactMap(\.value)
        guard numbers.count == parts.count else { return evidence.value(nil) }
        let total = numbers.reduce(0, +)
        return evidence.value(total.isFinite ? total : nil)
    }
}

struct PlanBounds {
    var first: P3<Date>?
    var byStop: [UUID: P3<Date>] = [:]
    var conflicts: [UUID] = []
}

enum PlanPasses {
    static func advance(_ date: P3<Date>, _ seconds: P3<Double>, sign: Double = 1) throws -> P3<Date> {
        let result = date.value.flatMap { start in seconds.value.map { start.addingTimeInterval(sign * $0) } }
        try validatePlanningDate(result)
        return PlanningEvidence([date.provenance, seconds.provenance]).value(result)
    }

    static func backward(_ visits: [PlanningVisit], route: PlanningEvidence) throws -> PlanBounds {
        var bounds = PlanBounds()
        var blocked: P3<Date>?
        for visit in visits.reversed() {
            try Task.checkCancellation()
            let rule = visit.rule
            let downstream = try bounds.first.map { try advance($0, visit.walkBack, sign: -1) }
            var evidence = route
            evidence.add(PlanningEvidence([downstream?.provenance, rule.occupiedUntil?.provenance,
                                           rule.deadline?.provenance].compactMap { $0 }))
            if let occupied = rule.occupiedUntil, let downstream,
               occupied.hasFreshPlanningValue, downstream.hasFreshPlanningValue,
               let end = occupied.value, let limit = downstream.value, end > limit {
                bounds.conflicts.append(visit.stop.id)
                blocked = .unavailable(reason: "Occupied time conflicts with a downstream deadline")
            }
            if let blocked {
                bounds.first = blocked
            } else if rule.deadline != nil || downstream != nil {
                let arrival = downstream?.value?.addingTimeInterval(-visit.stop.dwellDuration)
                try validatePlanningDate(arrival)
                let limit = [arrival, rule.deadline?.value].compactMap { $0 }.min()
                evidence.add(visit.approach.provenance)
                let latest = limit.flatMap { instant in visit.approach.value.map { instant.addingTimeInterval(-$0) } }
                try validatePlanningDate(latest)
                bounds.first = evidence.value(latest)
            }
            if let first = bounds.first { bounds.byStop[visit.stop.id] = first }
        }
        return bounds
    }

    struct Forward {
        var visits: [MultiStopPlan.Visit] = []
        var constraints: [FeasibilityResult.Constraint] = []
        var remaining: [UUID: P3<Double>] = [:]
        var finish: P3<Date> = .unavailable(reason: "No visits")
        var minimum: P3<Double>
        var total: P3<Double>
        var fresh: Bool
    }

    static func forward(_ visits: [PlanningVisit], start: P3<Date>, battery: PlanningBattery,
                        origin: P3<GeoCoordinate>, mode: P3<RideMode>) throws -> Forward {
        let route = PlanningEvidence([mode.provenance, origin.provenance])
        var timing = route
        timing.add(start.provenance)
        var clock = timing.value(start.value)
        var cost: Double? = 0
        var costEvidence = route
        var batteryEvidence = battery.evidence
        var reserve = battery.evidence
        reserve.add(battery.reserveEvidence)
        var result = Forward(minimum: battery.evidence.value(nil), total: costEvidence.value(nil),
                             fresh: start.hasFreshPlanningValue && origin.hasFreshPlanningValue
                                 && mode.hasFreshPlanningValue && reserve.value(battery.reserveWh).hasFreshPlanningValue)
        if belowReserve(cost, battery: battery, evidence: batteryEvidence) { result.constraints.append(.reserve) }
        for visit in visits {
            try Task.checkCancellation()
            let arrival = try advance(clock, visit.approach)
            if let deadline = visit.rule.deadline, arrival.hasFreshPlanningValue, deadline.hasFreshPlanningValue,
               let entered = arrival.value, let due = deadline.value, entered > due {
                result.constraints.append(.deadline(stopID: visit.stop.id))
            }
            let releaseDate = arrival.value?.addingTimeInterval(visit.stop.dwellDuration)
            try validatePlanningDate(releaseDate)
            let release = PlanningEvidence([arrival.provenance]).value(releaseDate)
            let occupied = visit.rule.occupiedUntil
            if let occupied {
                let evidence = PlanningEvidence([release.provenance, occupied.provenance])
                result.finish = evidence.value(release.value.flatMap { left in occupied.value.map { max(left, $0) } })
            } else {
                result.finish = release
            }
            clock = visit.terminal ? result.finish : try advance(result.finish, visit.walkBack)
            let wh = visit.access?.wh ?? .unavailable(reason: "Local ride unavailable")
            costEvidence.add(wh.provenance)
            batteryEvidence.add(costEvidence)
            cost = cost.flatMap { sum in wh.value.map { sum + $0 } }
            let energy = battery.initialWh.flatMap { initial in cost.map { initial + battery.chargeCredit - $0 } }
            try validatePlanningNumber(cost)
            if belowReserve(cost, battery: battery, evidence: batteryEvidence),
               !result.constraints.contains(.reserve) { result.constraints.append(.reserve) }
            let percent = energy.flatMap { wh in battery.capacity.map { (wh / $0) * 100 } }
            let soc = batteryEvidence.value(percent.flatMap { $0.isFinite ? $0 : nil })
            result.remaining[visit.stop.id] = batteryEvidence.value(energy)
            result.visits.append(.init(stop: visit.stop, arrival: arrival, departure: result.finish,
                                       remainingSoCPercent: soc, rackID: visit.access?.rack.id))
            // The lowest charge along the way, not simply the last visit's.
            if result.visits.count == 1 || soc.value == nil {
                result.minimum = soc
            } else if let lowest = result.minimum.value, let value = soc.value, value < lowest {
                result.minimum = soc
            }
            result.fresh = result.fresh && clock.hasFreshPlanningValue && soc.hasFreshPlanningValue
                && (visit.rule.deadline?.hasFreshPlanningValue ?? true)
                && (visit.rule.minimumDwell.hasFreshPlanningValue)
                && (visit.access?.rideMeters.hasFreshPlanningValue ?? false)
        }
        result.total = costEvidence.value(cost)
        return result
    }

    private static func belowReserve(_ cost: Double?, battery: PlanningBattery,
                                     evidence: PlanningEvidence) -> Bool {
        guard let cost, let initial = battery.initialWh, let reserve = battery.reserveWh else { return false }
        var proof = evidence
        proof.add(battery.reserveEvidence)
        return proof.value(cost).hasFreshPlanningValue && reserve + cost - initial > battery.chargeCredit
    }
}
