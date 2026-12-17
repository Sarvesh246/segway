import Foundation

struct IntelligenceSnapshotAdapter: EnergyLearning, Sendable {
    let snapshot: LearningSnapshot
    let timeZone: TimeZone

    init(snapshot: LearningSnapshot, timeZone: TimeZone = .current) {
        self.snapshot = snapshot
        self.timeZone = timeZone
    }

    static func segmentHash(from: GeoCoordinate, to: GeoCoordinate) -> String {
        let fLat = Int((from.latitude * 10_000).rounded())
        let fLon = Int((from.longitude * 10_000).rounded())
        let tLat = Int((to.latitude * 10_000).rounded())
        let tLon = Int((to.longitude * 10_000).rounded())
        return "\(fLat),\(fLon)->\(tLat),\(tLon)"
    }

    func multiplier(from: GeoCoordinate, to: GeoCoordinate, mode: RideMode) -> P3<Double> {
        let key = Self.segmentHash(from: from, to: to)
        guard let estimate = snapshot.segmentIndex[key] else {
            return .estimated(1.0, confidence: 0, sampleCount: 0)
        }
        return PersonalEnergyModel().segmentMultiplier(
            segmentWhPerMile: estimate.whPerMile,
            modeBaselineWhPerMile: snapshot.baselines[mode]
        )
    }

    func seasonalFactor(at date: Date, fahrenheit: Double, mode: RideMode) -> P3<Double> {
        let baseline = snapshot.baselines[mode].value ?? defaultWhPerMile(for: mode)
        return PersonalEnergyModel().seasonalFactor(
            at: date,
            fahrenheit: fahrenheit,
            mode: mode,
            bins: snapshot.seasonalBins,
            baselineWhPerMile: baseline,
            timeZone: timeZone
        )
    }

    func usableCapacityWh(at date: Date) -> P3<Double> {
        _ = date
        return snapshot.usableCapacityWh
    }

    func energyInputs(
        mode: P3<RideMode>,
        recovery: P3<RecoveryLevel>,
        massKg: P3<Double>,
        chargePercent: P3<Double>,
        fallbackReservePercent: P3<Double>
    ) -> EnergyInputs {
        let reserve: P3<Double> = {
            if let learned = snapshot.adaptiveReservePercent.value, learned.isFinite {
                return snapshot.adaptiveReservePercent
            }
            return fallbackReservePercent
        }()
        return EnergyInputs(
            mode: mode,
            recovery: recovery,
            massKg: massKg,
            usableWh: snapshot.usableCapacityWh,
            chargePercent: chargePercent,
            reservePercent: reserve,
            rates: snapshot.baselines
        )
    }

    func visitPrepOverhead() -> P3<TimeInterval> {
        snapshot.prepOverhead
    }

    func applying(to frame: PlanningFrame) -> PlanningFrame {
        let e = frame.intent.energy
        let usable = snapshot.usableCapacityWh.value != nil ? snapshot.usableCapacityWh : e.usableWh
        let reserve = snapshot.adaptiveReservePercent.value != nil ? snapshot.adaptiveReservePercent : e.reservePercent
        let updatedEnergy = EnergyInputs(
            mode: e.mode,
            recovery: e.recovery,
            massKg: e.massKg,
            usableWh: usable,
            chargePercent: e.chargePercent,
            reservePercent: reserve,
            rates: snapshot.baselines
        )
        let updatedRules = frame.intent.rules.mapValues { rule -> VisitRule in
            let prep = rule.prep.value != nil ? rule.prep : snapshot.prepOverhead
            return VisitRule(
                deadline: rule.deadline,
                occupiedUntil: rule.occupiedUntil,
                prep: prep,
                lock: rule.lock,
                minimumDwell: rule.minimumDwell,
                optionalPriority: rule.optionalPriority,
                substitutes: rule.substitutes
            )
        }
        let updatedIntent = TripIntent(
            id: frame.intent.id,
            origin: frame.intent.origin,
            earliestStart: frame.intent.earliestStart,
            requestedStart: frame.intent.requestedStart,
            stops: frame.intent.stops,
            rules: updatedRules,
            energy: updatedEnergy,
            supply: frame.intent.supply
        )
        return PlanningFrame(
            revision: frame.revision,
            now: frame.now,
            intent: updatedIntent,
            costs: frame.costs,
            prechargeWh: frame.prechargeWh
        )
    }

    private func defaultWhPerMile(for mode: RideMode) -> Double {
        switch mode { case .eco: 11.0; case .drive: 15.0; case .sport: 21.0 }
    }
}
