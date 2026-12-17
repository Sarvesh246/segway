import Foundation

enum ChargeWindowCalculator {
    static func seconds(energyWh: Double, netWatts: Double) -> TimeInterval? {
        guard energyWh.isFinite, energyWh >= 0, netWatts.isFinite, netWatts > 0 else { return nil }
        let seconds = (energyWh / netWatts) * 3_600
        return seconds.isFinite ? seconds : nil
    }

    static func proposal(_ frame: PlanningFrame, evaluation: PlanEvaluation) throws -> ChargeWindowProposal? {
        guard let supply = frame.intent.supply else { return nil }
        let energy = frame.intent.energy
        let battery = try PlanningBattery(energy)
        try validatePlanningDate(supply.availableFrom.value)
        try validatePlanningDate(supply.availableUntil.value)
        try validatePlanningNumber(supply.netWatts.value)
        try validatePlanningNumber(supply.ceilingPercent.value, in: 0...100)
        var evidence = battery.evidence
        evidence.add(battery.reserveEvidence)
        let total = evaluation.plan.totalEnergyWh
        let departure = evaluation.plan.departure
        guard total.hasFreshPlanningValue, departure.hasFreshPlanningValue,
              let costs = total.value, let start = departure.value,
              let capacity = battery.capacity, let initial = battery.initialWh, let reserve = battery.reserveWh,
              let charge = energy.chargePercent.value, evidence.value(initial).hasFreshPlanningValue else {
            throw PlanningSearchError.incomplete
        }
        let need = max(0, reserve + costs - initial)
        guard need > 0 else { return nil }
        guard supply.availableFrom.hasFreshPlanningValue, supply.availableUntil.hasFreshPlanningValue,
              supply.netWatts.hasFreshPlanningValue, supply.ceilingPercent.hasFreshPlanningValue,
              let from = supply.availableFrom.value, let until = supply.availableUntil.value,
              let watts = supply.netWatts.value, let ceiling = supply.ceilingPercent.value else {
            throw PlanningSearchError.incomplete
        }
        let target = charge + 100 * (need / capacity)
        guard from <= until else { throw NavigationFailure.invalidInput }
        guard target <= min(100, ceiling), let duration = seconds(energyWh: need, netWatts: watts) else { return nil }
        let end = min(start, until)
        let begin = end.addingTimeInterval(-ceil(duration))
        guard begin >= max(frame.now, from) else { return nil }
        evidence.add(PlanningEvidence([supply.availableFrom.provenance, supply.availableUntil.provenance,
                                       supply.netWatts.provenance, supply.ceilingPercent.provenance,
                                       departure.provenance, total.provenance]))
        return ChargeWindowProposal(start: evidence.value(begin), end: evidence.value(end),
                                    addedWh: evidence.value(need), targetPercent: evidence.value(target))
    }
}
