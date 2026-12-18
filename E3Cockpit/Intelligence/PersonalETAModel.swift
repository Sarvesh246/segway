import Foundation

struct PersonalETAModel: Sendable {
    static let emaAlpha = 0.20
    static let outlierSigmaLimit = 2.5
    static let minGatingSamples = 5
    static let minSpeedMPH = 3.0
    static let maxSpeedMPH = 22.0
    static let defaultIntersectionWaitSeconds = 15.0
    static let brakingDecelerationMPS2 = 2.0

    static func accelerationMPS2(for mode: RideMode) -> Double {
        switch mode {
        case .eco: 0.9
        case .drive: 1.2
        case .sport: 1.6
        }
    }

    static func priorModeSpeed(for mode: RideMode) -> P3<Double> {
        .estimated(EnergyPredictor.speedMPH(for: mode), confidence: 0, sampleCount: 0)
    }

    static func priorIntersectionWait() -> P3<Double> {
        .estimated(defaultIntersectionWaitSeconds, confidence: 0, sampleCount: 0)
    }

    static func priorBias() -> P3<TimeInterval> {
        .estimated(0, confidence: 0, sampleCount: 0)
    }

    func effectiveSpeedMPH(
        mode: RideMode,
        modeBaselineMPH: P3<Double>,
        segmentSpeedMPH: P3<Double>,
        requiresDismount: Bool = false
    ) -> P3<Double> {
        let vm = modeBaselineMPH.value ?? EnergyPredictor.speedMPH(for: mode)
        let (modeConf, modeCount) = provenanceInfo(modeBaselineMPH)
        let (segConf, segCount) = provenanceInfo(segmentSpeedMPH)

        let rawEffective: Double
        if let vs = segmentSpeedMPH.value, segCount > 0 {
            let ws = Double(segCount) / Double(segCount + 5)
            rawEffective = ws * vs + (1.0 - ws) * vm
        } else {
            rawEffective = vm
        }

        let clamped = requiresDismount
            ? min(rawEffective, Self.minSpeedMPH)
            : min(max(rawEffective, Self.minSpeedMPH), Self.maxSpeedMPH)

        if segCount > 0 && modeCount > 0 {
            return .estimated(clamped, confidence: min(segConf, modeConf), sampleCount: segCount + modeCount)
        } else if segCount > 0 {
            return .estimated(clamped, confidence: segConf, sampleCount: segCount)
        } else if modeCount > 0 {
            return .estimated(clamped, confidence: modeConf, sampleCount: modeCount)
        } else {
            return .estimated(clamped, confidence: 0, sampleCount: 0)
        }
    }

    @discardableResult
    func updateModeSpeed(
        observedMPH: Double,
        mode: RideMode,
        current: inout P3<Double>,
        variance: inout Double
    ) -> Bool {
        guard observedMPH.isFinite, observedMPH > 0 else { return false }
        let clamped = min(max(observedMPH, Self.minSpeedMPH), Self.maxSpeedMPH)
        let fallback = EnergyPredictor.speedMPH(for: mode)
        return updateGatedEMA(observation: clamped, priorValue: fallback, current: &current, variance: &variance)
    }

    func accelerationPenaltySeconds(
        cruisingSpeedMPH: Double,
        mode: RideMode,
        segmentMiles: Double
    ) -> TimeInterval {
        guard cruisingSpeedMPH.isFinite, cruisingSpeedMPH > 0, segmentMiles.isFinite, segmentMiles > 0 else { return 0 }
        let v = cruisingSpeedMPH * EnergyPredictor.metersPerMile / 3_600.0
        let a = Self.accelerationMPS2(for: mode)
        let d = Self.brakingDecelerationMPS2
        let lengthMeters = segmentMiles * EnergyPredictor.metersPerMile
        let vPeak = min(v, sqrt(2.0 * lengthMeters * (a * d) / (a + d)))
        return 0.5 * vPeak * ((1.0 / a) + (1.0 / d))
    }

    @discardableResult
    func updateIntersectionWait(
        observedWaitSeconds: Double,
        current: inout P3<TimeInterval>,
        variance: inout Double
    ) -> Bool {
        guard observedWaitSeconds.isFinite, observedWaitSeconds >= 0 else { return false }
        let clamped = min(max(observedWaitSeconds, 0.0), 120.0)
        return updateGatedEMA(
            observation: clamped,
            priorValue: Self.defaultIntersectionWaitSeconds,
            current: &current,
            variance: &variance,
            minSigma: 5
        )
    }

    @discardableResult
    func updateSystematicBias(
        predictedSeconds: TimeInterval,
        actualSeconds: TimeInterval,
        current: inout P3<TimeInterval>,
        variance: inout Double
    ) -> Bool {
        guard predictedSeconds.isFinite, actualSeconds.isFinite else { return false }
        let errorSeconds = min(max(actualSeconds - predictedSeconds, -1_800.0), 1_800.0)
        return updateGatedEMA(observation: errorSeconds, priorValue: 0.0, current: &current, variance: &variance,
                              minSigma: 30)
    }

    func applyBiasCorrection(rawSeconds: TimeInterval, bias: P3<TimeInterval>) -> P3<TimeInterval> {
        guard rawSeconds.isFinite, rawSeconds >= 0 else {
            return .unavailable(reason: "Invalid raw duration")
        }
        let (conf, count) = provenanceInfo(bias)
        guard count > 0, let biasValue = bias.value else {
            return .estimated(rawSeconds, confidence: 0, sampleCount: 0)
        }
        let weight = Double(count) / Double(count + 5)
        let corrected = max(0.0, rawSeconds + weight * biasValue)
        return .estimated(corrected, confidence: conf, sampleCount: count)
    }

    func segmentDurationSeconds(
        miles: Double,
        mode: RideMode,
        modeBaselineMPH: P3<Double>,
        segmentSpeedMPH: P3<Double>,
        requiresDismount: Bool = false,
        stopCount: Int = 0,
        intersectionWait: P3<TimeInterval> = priorIntersectionWait()
    ) -> P3<TimeInterval> {
        guard miles.isFinite, miles >= 0 else { return .unavailable(reason: "Invalid segment distance") }
        let speed = effectiveSpeedMPH(
            mode: mode, modeBaselineMPH: modeBaselineMPH,
            segmentSpeedMPH: segmentSpeedMPH, requiresDismount: requiresDismount
        )
        guard let v = speed.value, v > 0 else { return .unavailable(reason: "Speed unavailable") }
        let cruiseSeconds = (miles / v) * 3_600.0
        let stops = max(0, stopCount)
        let accelPenalty = stops > 0 ? Double(stops) * accelerationPenaltySeconds(cruisingSpeedMPH: v, mode: mode, segmentMiles: miles / Double(stops)) : 0
        let waitPerStop = intersectionWait.value ?? Self.defaultIntersectionWaitSeconds
        let total = cruiseSeconds + accelPenalty + Double(stops) * waitPerStop
        let (_, count) = provenanceInfo(speed)
        let conf = count > 0 ? Double(count) / Double(count + 5) : 0
        return .estimated(total, confidence: conf, sampleCount: count)
    }

    private func updateGatedEMA(
        observation x: Double,
        priorValue: Double,
        current: inout P3<Double>,
        variance: inout Double,
        minSigma: Double = 1.0
    ) -> Bool {
        let (_, count) = provenanceInfo(current)
        let prevMean = current.value ?? priorValue
        guard count > 0 else {
            current = .estimated(x, confidence: 1.0 / 6.0, sampleCount: 1)
            variance = 0.0
            return true
        }
        if count >= Self.minGatingSamples {
            let z = abs(x - prevMean) / max(sqrt(max(variance, 0)), minSigma)
            if z > Self.outlierSigmaLimit { return false }
        }
        let nextMean = (1.0 - Self.emaAlpha) * prevMean + Self.emaAlpha * x
        let nextVar = (1.0 - Self.emaAlpha) * variance + Self.emaAlpha * (x - prevMean) * (x - nextMean)
        let nextCount = count + 1
        current = .estimated(nextMean, confidence: Double(nextCount) / Double(nextCount + 5), sampleCount: nextCount)
        variance = max(0.0, nextVar)
        return true
    }

    private func provenanceInfo<T: Sendable>(_ reading: P3<T>) -> (confidence: Double, sampleCount: Int) {
        switch reading.provenance {
        case .estimated(let conf, let count): (conf, count)
        case .measured: (1.0, 1)
        default: (0.0, 0)
        }
    }
}
