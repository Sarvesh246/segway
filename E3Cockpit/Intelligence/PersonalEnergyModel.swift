import Foundation

struct PersonalEnergyModel: Sendable {
    static let emaAlpha = 0.20
    static let outlierSigmaLimit = 2.5
    static let minGatingSamples = 5
    /// Real rides vary at least this much; a near-zero variance must not reject everything.
    static let minSigmaWhPerMile = 2.0
    static let minWhPerMile = 5.0
    static let maxWhPerMile = 45.0
    static let minSeasonalFactor = 0.75
    static let maxSeasonalFactor = 1.60
    static let minSegmentMultiplier = 0.50
    static let maxSegmentMultiplier = 2.00

    @discardableResult
    func updateBaseline(
        observedWhPerMile: Double,
        seasonalFactor: Double = 1.0,
        gradeFactor: Double = 1.0,
        mode: RideMode,
        baselines: inout EnergyBaselines,
        variance: inout Double
    ) -> Bool {
        guard observedWhPerMile.isFinite, observedWhPerMile > 0,
              seasonalFactor.isFinite, seasonalFactor > 0,
              gradeFactor.isFinite, gradeFactor > 0 else { return false }

        let normalized = observedWhPerMile / (seasonalFactor * gradeFactor)
        let clamped = min(max(normalized, Self.minWhPerMile), Self.maxWhPerMile)
        var current = baselines[mode]
        let count = sampleCount(of: current)
        let prevMean = current.value ?? defaultPriorWhPerMile(for: mode)

        if count >= Self.minGatingSamples {
            let z = abs(clamped - prevMean) / max(sqrt(max(variance, 0)), Self.minSigmaWhPerMile)
            if z > Self.outlierSigmaLimit { return false }
        }

        // EMA update: 0.8 * old + 0.2 * new initialized from Sport 21, Drive 15, Eco 11 Wh/mi
        let nextMean = (1.0 - Self.emaAlpha) * prevMean + Self.emaAlpha * clamped
        let nextVar = count == 0
            ? (clamped - prevMean) * (clamped - prevMean)
            : (1.0 - Self.emaAlpha) * variance + Self.emaAlpha * (clamped - prevMean) * (clamped - nextMean)
        let nextCount = count + 1

        current = .estimated(
            nextMean,
            confidence: Double(nextCount) / Double(nextCount + 5),
            sampleCount: nextCount
        )
        baselines[mode] = current
        variance = max(0.0, nextVar)
        return true
    }

    func segmentMultiplier(
        segmentWhPerMile: P3<Double>,
        modeBaselineWhPerMile: P3<Double>
    ) -> P3<Double> {
        let count = sampleCount(of: segmentWhPerMile)
        guard count > 0,
              let segWh = segmentWhPerMile.value, segWh.isFinite, segWh > 0,
              let baseWh = modeBaselineWhPerMile.value, baseWh.isFinite, baseWh > 0 else {
            return .estimated(1.0, confidence: 0, sampleCount: 0)
        }
        let raw = min(max(segWh / baseWh, Self.minSegmentMultiplier), Self.maxSegmentMultiplier)
        let weight = Double(count) / Double(count + 5)
        let blended = weight * raw + (1.0 - weight) * 1.0
        return .estimated(blended, confidence: weight, sampleCount: count)
    }

    func seasonalFactor(
        at date: Date,
        fahrenheit: Double,
        mode: RideMode,
        bins: [SeasonalEnergyBin],
        baselineWhPerMile: Double,
        timeZone: TimeZone = .current
    ) -> P3<Double> {
        let prior = staticColdFactor(fahrenheit: fahrenheit)
        guard fahrenheit.isFinite, baselineWhPerMile.isFinite, baselineWhPerMile > 0 else {
            return .estimated(prior, confidence: 0, sampleCount: 0)
        }
        let season = Self.season(for: date, timeZone: timeZone)
        let celsius = (fahrenheit - 32.0) * 5.0 / 9.0
        guard let bin = matchingBin(season: season, celsius: celsius, mode: mode, in: bins),
              let binWh = bin.whPerMile.value, binWh.isFinite, binWh > 0 else {
            return .estimated(prior, confidence: 0, sampleCount: 0)
        }

        let count = sampleCount(of: bin.whPerMile)
        guard count > 0 else {
            return .estimated(prior, confidence: 0, sampleCount: 0)
        }
        let empirical = min(max(binWh / baselineWhPerMile, Self.minSeasonalFactor), Self.maxSeasonalFactor)
        // Smoothly replaces the static +1%/degF cold constant as sample count rises.
        let weight = Double(count) / Double(count + 5)
        let factor = weight * empirical + (1.0 - weight) * prior
        return .estimated(factor, confidence: weight, sampleCount: count)
    }

    func updateSeasonalBin(
        observedWhPerMile: Double,
        date: Date,
        fahrenheit: Double,
        windMPH: Double,
        mode: RideMode,
        bins: inout [SeasonalEnergyBin],
        timeZone: TimeZone = .current
    ) {
        guard observedWhPerMile.isFinite, observedWhPerMile > 0, fahrenheit.isFinite else { return }
        let clampedWh = min(max(observedWhPerMile, Self.minWhPerMile), Self.maxWhPerMile)
        let season = Self.season(for: date, timeZone: timeZone)
        let celsius = (fahrenheit - 32.0) * 5.0 / 9.0
        let (minC, maxC) = Self.temperatureBounds(for: celsius)
        _ = windMPH

        if let idx = bins.firstIndex(where: {
            $0.season == season && $0.rideMode == mode
                && $0.minimumTemperatureCelsius == minC && $0.maximumTemperatureCelsius == maxC
        }) {
            let prev = bins[idx].whPerMile
            let prevCount = sampleCount(of: prev)
            let prevMean = prev.value ?? clampedWh
            let nextMean = prevCount == 0 ? clampedWh : (1.0 - Self.emaAlpha) * prevMean + Self.emaAlpha * clampedWh
            let nextCount = prevCount + 1
            bins[idx].whPerMile = .estimated(
                nextMean,
                confidence: Double(nextCount) / Double(nextCount + 5),
                sampleCount: nextCount
            )
        } else {
            let newBin = SeasonalEnergyBin(
                season: season,
                rideMode: mode,
                minimumTemperatureCelsius: minC,
                maximumTemperatureCelsius: maxC,
                whPerMile: .estimated(clampedWh, confidence: 1.0 / 6.0, sampleCount: 1)
            )
            bins.append(newBin)
        }
    }

    func staticColdFactor(fahrenheit: Double) -> Double {
        guard fahrenheit.isFinite else { return 1.0 }
        return 1.0 + 0.01 * max(0.0, 55.0 - fahrenheit)
    }

    private func matchingBin(
        season: SeasonalEnergyBin.Season,
        celsius: Double,
        mode: RideMode,
        in bins: [SeasonalEnergyBin]
    ) -> SeasonalEnergyBin? {
        bins.first { bin in
            bin.season == season && (bin.rideMode == nil || bin.rideMode == mode)
                && (bin.minimumTemperatureCelsius.map { celsius >= $0 } ?? true)
                && (bin.maximumTemperatureCelsius.map { celsius < $0 } ?? true)
        }
    }

    private static func season(for date: Date, timeZone: TimeZone) -> SeasonalEnergyBin.Season {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        switch cal.component(.month, from: date) {
        case 12, 1, 2: return .winter
        case 3, 4, 5: return .spring
        case 6, 7, 8: return .summer
        default: return .autumn
        }
    }

    private static func temperatureBounds(for celsius: Double) -> (Double?, Double?) {
        switch celsius {
        case ..<10: (nil, 10)
        case 10..<20: (10, 20)
        case 20..<30: (20, 30)
        default: (30, nil)
        }
    }

    private func defaultPriorWhPerMile(for mode: RideMode) -> Double {
        switch mode { case .eco: 11.0; case .drive: 15.0; case .sport: 21.0 }
    }

    private func sampleCount(of value: P3<Double>) -> Int {
        if case .estimated(_, let count) = value.provenance { return count }
        return 0
    }
}
