import Foundation

struct PlanningEvidence: Sendable {
    private var confidence: Double?
    private var samples: Int?
    private var stale: Date?
    private var missing: String?

    init(_ values: [DataProvenance] = []) {
        for value in values { add(value) }
    }

    mutating func add(_ value: DataProvenance) {
        switch value {
        case .measured: break
        case .stale(let date): stale = min(stale ?? date, date)
        case .unavailable(let reason): missing = missing ?? reason
        case .estimated(let quality, let count):
            confidence = min(confidence ?? quality, quality)
            samples = min(samples ?? count, count)
        }
    }

    mutating func add(_ evidence: Self) {
        if let date = evidence.stale { add(.stale(lastMeasured: date)) }
        if let reason = evidence.missing { add(.unavailable(reason: reason)) }
        if let confidence = evidence.confidence, let samples = evidence.samples {
            add(.estimated(confidence: confidence, sampleCount: samples))
        }
    }

    mutating func limitSamples(_ count: Int) {
        samples = min(samples ?? count, count)
    }

    func value<T: Sendable>(_ value: T?) -> P3<T> {
        if let missing { return .unavailable(reason: missing) }
        guard let value else { return .unavailable(reason: "Required local planning evidence unavailable") }
        if let stale { return .stale(value, lastMeasured: stale) }
        return .estimated(value, confidence: confidence ?? 0, sampleCount: samples ?? 0)
    }
}

extension ProvenancedValue {
    var hasFreshPlanningValue: Bool {
        switch provenance {
        case .measured, .estimated: return value != nil
        case .stale, .unavailable: return false
        }
    }
}

func validatePlanningNumber(_ value: Double?, in range: ClosedRange<Double> = 0...Double.greatestFiniteMagnitude) throws {
    if let value, !range.contains(value) { throw NavigationFailure.invalidInput }
}

func validatePlanningDate(_ value: Date?) throws {
    if let value, !value.timeIntervalSinceReferenceDate.isFinite { throw NavigationFailure.invalidInput }
}

struct PlanningBattery {
    let capacity, initialWh, reserveWh: Double?
    let evidence: PlanningEvidence
    let reserveEvidence: DataProvenance
    let chargeCredit: Double

    init(_ energy: EnergyInputs, credit: P3<Double>? = nil) throws {
        let capacity = energy.usableWh.value
        let charge = energy.chargePercent.value
        let reserve = energy.reservePercent.value
        try validatePlanningNumber(capacity)
        if capacity == 0 { throw NavigationFailure.invalidInput }
        try validatePlanningNumber(charge, in: 0...100)
        try validatePlanningNumber(reserve, in: 0...100)
        self.capacity = capacity
        try validatePlanningNumber(credit?.value)
        chargeCredit = credit?.value ?? 0
        initialWh = capacity.flatMap { c in charge.map { planningWattHours(capacity: c, percent: $0) } }
        reserveWh = capacity.flatMap { c in reserve.map { planningWattHours(capacity: c, percent: $0) } }
        evidence = PlanningEvidence([energy.usableWh.provenance, energy.chargePercent.provenance]
                                    + [credit?.provenance].compactMap { $0 })
        reserveEvidence = energy.reservePercent.provenance
    }
}

/// Preserve equality at percentage boundaries without overflowing on a finite capacity.
func planningWattHours(capacity: Double, percent: Double) -> Double {
    let product = capacity * percent
    return product.isFinite ? product / 100 : capacity * (percent / 100)
}
