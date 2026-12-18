import Foundation
import CommonCrypto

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
        let bytes = Array("\(fLat),\(fLon)->\(tLat),\(tLon)".utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        bytes.withUnsafeBytes { _ = CC_SHA256($0.baseAddress, CC_LONG(bytes.count), &digest) }
        return Data(digest).base64EncodedString()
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

/// Retain directional IDs and speeds, never the GPS trace. Skip long gaps and walking legs.
struct SegmentObservations {
    private var anchor: (point: GeoCoordinate, date: Date)?
    private(set) var ids: [String] = []
    private(set) var speeds: [String: ProvenancedValue<Double>] = [:]
    private(set) var mode: ProvenancedValue<RideMode>?
    private var mixed = false

    mutating func append(_ point: GeoCoordinate, at date: Date, telemetry: ScooterTelemetry, riding: Bool) {
        guard riding, let speed = telemetry.speedMPH.live, speed > 0 else {
            anchor = nil
            return
        }
        // One dropped mode poll isn't a mode change.
        let dropped = telemetry.rideMode.live == nil && mode?.live != nil
        if !mixed && !dropped {
            if let previous = mode, previous.live != telemetry.rideMode.live {
                mixed = true
                mode = .unavailable(reason: "Multiple modes")
            } else { mode = telemetry.rideMode }
        }
        guard let start = anchor else { anchor = (point, date); return }
        let seconds = date.timeIntervalSince(start.date)
        guard seconds > 0, seconds <= 90 else { anchor = (point, date); return }
        let meters = start.point.distance(to: point)
        guard meters >= 75 else { return }
        anchor = (point, date)
        guard meters <= 150 else { return }
        let mph = meters / EnergyPredictor.metersPerMile * 3600 / seconds
        guard mph.isFinite, mph > 0, mph <= 30 else { return }
        let id = IntelligenceSnapshotAdapter.segmentHash(from: start.point, to: point)
        ids.append(id)
        speeds[id] = .measured(mph, at: date)
    }
}
