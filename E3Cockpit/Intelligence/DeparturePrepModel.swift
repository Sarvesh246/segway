import Foundation

struct OriginOverheadEstimate: Equatable, Sendable {
    let originKey: String
    let prepOverhead: P3<TimeInterval>
    let exitOverhead: P3<TimeInterval>
    let walkOverhead: P3<TimeInterval>
}

struct DepartureAlert: Equatable, Sendable {
    let originKey: String?
    let startGettingReadyAt: P3<Date>
    let latestWheelRollAt: P3<Date>
    let totalOverheadSeconds: P3<TimeInterval>
}

struct DeparturePrepModel: Sendable {
    static let emaAlpha = 0.20
    static let outlierSigmaLimit = 2.5
    static let minGatingSamples = 5
    static let maxOverheadSeconds = 900.0

    @discardableResult
    func updatePrepOverhead(
        observedSeconds: Double,
        profile: IntelligenceProfile,
        variance: inout Double
    ) -> Bool {
        var current = profile.prepOverhead
        let accepted = updateOriginOverhead(observedSeconds: observedSeconds, current: &current, variance: &variance)
        if accepted { profile.prepOverhead = current }
        return accepted
    }

    @discardableResult
    func updateExitOverhead(
        observedSeconds: Double,
        profile: IntelligenceProfile,
        variance: inout Double
    ) -> Bool {
        var current = profile.exitOverhead
        let accepted = updateOriginOverhead(observedSeconds: observedSeconds, current: &current, variance: &variance)
        if accepted { profile.exitOverhead = current }
        return accepted
    }

    @discardableResult
    func updateOriginOverhead(
        observedSeconds: Double,
        current: inout P3<TimeInterval>,
        variance: inout Double
    ) -> Bool {
        guard observedSeconds.isFinite, observedSeconds >= 0 else { return false }
        let clamped = min(observedSeconds, Self.maxOverheadSeconds)
        let count: Int = { if case .estimated(_, let n) = current.provenance { return n }; return 0 }()
        guard count > 0, let prevMean = current.value else {
            current = .estimated(clamped, confidence: 1.0 / 6.0, sampleCount: 1)
            variance = 0.0
            return true
        }
        if count >= Self.minGatingSamples {
            let z = abs(clamped - prevMean) / max(sqrt(max(variance, 0)), 30)
            if z > Self.outlierSigmaLimit { return false }
        }
        let nextMean = (1.0 - Self.emaAlpha) * prevMean + Self.emaAlpha * clamped
        let nextVar = (1.0 - Self.emaAlpha) * variance + Self.emaAlpha * (clamped - prevMean) * (clamped - nextMean)
        let n = count + 1
        current = .estimated(nextMean, confidence: Double(n) / Double(n + 5), sampleCount: n)
        variance = max(0.0, nextVar)
        return true
    }

    func recommendedWheelRoll(
        latestDeparture: Date,
        prepOverhead: P3<TimeInterval>
    ) -> P3<Date> {
        guard let prepSeconds = prepOverhead.value, prepSeconds.isFinite, prepSeconds >= 0 else {
            return .unavailable(reason: "Prep overhead not learned")
        }
        let wheelRoll = latestDeparture.addingTimeInterval(-prepSeconds)
        let (conf, count) = provenanceStats(prepOverhead)
        return .estimated(wheelRoll, confidence: conf, sampleCount: count)
    }

    func departureAlert(
        latestDeparture: Date,
        originKey: String? = nil,
        prepOverhead: P3<TimeInterval>,
        exitOverhead: P3<TimeInterval>,
        walkOverhead: P3<TimeInterval> = .estimated(0, confidence: 0, sampleCount: 0)
    ) -> DepartureAlert {
        let components = [prepOverhead, exitOverhead, walkOverhead]
        let available = components.compactMap { reading -> (Double, Double, Int)? in
            guard let val = reading.value, val.isFinite, val >= 0 else { return nil }
            let (conf, count) = provenanceStats(reading)
            return (val, conf, count)
        }
        guard !available.isEmpty else {
            let unavailableDate = P3<Date>.unavailable(reason: "Departure overhead not learned")
            return DepartureAlert(
                originKey: originKey,
                startGettingReadyAt: unavailableDate,
                latestWheelRollAt: unavailableDate,
                totalOverheadSeconds: .unavailable(reason: "Departure overhead not learned")
            )
        }

        let totalSeconds = available.reduce(0.0) { $0 + $1.0 }
        let learned = available.filter { $0.2 > 0 }
        let minConf = learned.map(\.1).min() ?? 0.0
        let totalSamples = learned.map(\.2).reduce(0, +)
        let totalOverhead = P3<TimeInterval>.estimated(totalSeconds, confidence: minConf, sampleCount: totalSamples)
        let startReady = P3<Date>.estimated(
            latestDeparture.addingTimeInterval(-totalSeconds),
            confidence: minConf,
            sampleCount: totalSamples
        )
        let wheelRoll = recommendedWheelRoll(latestDeparture: latestDeparture, prepOverhead: prepOverhead)
        return DepartureAlert(
            originKey: originKey,
            startGettingReadyAt: startReady,
            latestWheelRollAt: wheelRoll,
            totalOverheadSeconds: totalOverhead
        )
    }

    private func provenanceStats(_ reading: P3<TimeInterval>) -> (Double, Int) {
        switch reading.provenance {
        case .estimated(let conf, let n): return (conf, n)
        case .measured: return (1.0, 1)
        case .stale, .unavailable: return (0.0, 0)
        }
    }
}
