import Foundation

struct ChargingAndAgingModel: Sendable {
    static let minSessionSeconds: TimeInterval = 15 * 60
    static let clusterToleranceMinutes = 60
    static let minDeltaSoCPercent = 25.0
    static let minCleanTempCelsius = 15.0
    static let maxCleanTempCelsius = 32.0
    static let minCleanRidesForCapacity = 30
    static let rollingWindowMaxCount = 60
    static let minCapacityWh = 170.0   // 0.50 * 340 Wh
    static let maxCapacityWh = 357.0   // 1.05 * 340 Wh
    static let slowCapacityAlpha = 0.10
    static let windowAlpha = 0.25
    static let outlierSigmaLimit = 2.5
    static let minSigmaCapacityWh = 15.0

    func observeChargingSession(
        plugIn: Date,
        unplug: Date,
        peakSoCPercent: Double,
        startSoCPercent: Double? = nil,
        timeZone: TimeZone,
        windows: inout [ChargingWindow]
    ) {
        guard unplug.timeIntervalSince(plugIn) >= Self.minSessionSeconds,
              peakSoCPercent.isFinite, (0...100).contains(peakSoCPercent) else { return }
        _ = startSoCPercent

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let weekday = tripWeekday(cal.component(.weekday, from: plugIn))
        let startMin = cal.component(.hour, from: plugIn) * 60 + cal.component(.minute, from: plugIn)
        let endMin = cal.component(.hour, from: unplug) * 60 + cal.component(.minute, from: unplug)

        if let idx = windows.firstIndex(where: {
            circularMinuteDistance(startMin, $0.startMinuteOfDay) <= Self.clusterToleranceMinutes
                && circularMinuteDistance(endMin, $0.endMinuteOfDay) <= Self.clusterToleranceMinutes
        }) {
            var existing = windows[idx]
            if !existing.weekdays.contains(weekday) { existing.weekdays.append(weekday) }
            existing.startMinuteOfDay = circularEMA(current: existing.startMinuteOfDay, observed: startMin, alpha: Self.windowAlpha)
            existing.endMinuteOfDay = circularEMA(current: existing.endMinuteOfDay, observed: endMin, alpha: Self.windowAlpha)
            let prevTarget = existing.targetSoCPercent ?? peakSoCPercent
            existing.targetSoCPercent = (1.0 - Self.windowAlpha) * prevTarget + Self.windowAlpha * peakSoCPercent
            windows[idx] = existing
        } else {
            windows.append(ChargingWindow(
                weekdays: [weekday],
                timeZoneID: timeZone.identifier,
                startMinuteOfDay: startMin,
                endMinuteOfDay: endMin,
                targetSoCPercent: peakSoCPercent
            ))
        }
    }

    func typicalStartingSoC(from samples: [Double]) -> P3<Double> {
        let valid = samples.filter { $0.isFinite && (0...100).contains($0) }
        guard !valid.isEmpty else { return .unavailable(reason: "No starting SoC samples") }
        let sorted = valid.sorted()
        let median = sorted[sorted.count / 2]
        let n = valid.count
        return .estimated(median, confidence: Double(n) / Double(n + 5), sampleCount: n)
    }

    @discardableResult
    func observeCapacity(
        measuredDeltaWh: Double,
        deltaSoCPercent: Double,
        chargeCycles: ProvenancedValue<Int>,
        ambientCelsius: Double? = nil,
        at date: Date,
        profile: IntelligenceProfile,
        variance: inout Double
    ) -> Bool {
        guard measuredDeltaWh.isFinite, measuredDeltaWh > 0,
              deltaSoCPercent.isFinite, deltaSoCPercent >= Self.minDeltaSoCPercent else { return false }

        // Reject cold/extreme ambient temperatures so cold voltage sag never mimics permanent battery fade.
        guard let tempC = ambientCelsius, tempC.isFinite,
              (Self.minCleanTempCelsius...Self.maxCleanTempCelsius).contains(tempC) else { return false }

        let rawCapacity = measuredDeltaWh / (deltaSoCPercent / 100.0)
        let clamped = min(max(rawCapacity, Self.minCapacityWh), Self.maxCapacityWh)
        // Gate before storing so one bad session can't drag the rolling median.
        let previous = profile.capacityHistory.compactMap(\.usableWh.value).sorted()
        if previous.count >= 5 {
            let median = previous[previous.count / 2]
            let sigma = max(sqrt(max(variance, 0)), Self.minSigmaCapacityWh)
            if abs(clamped - median) / sigma > Self.outlierSigmaLimit { return false }
        }
        let observation = CapacityObservation(
            recordedAt: date,
            usableWh: .estimated(clamped, confidence: 0.5, sampleCount: 1),
            chargeCycles: chargeCycles
        )
        profile.capacityHistory = Array((profile.capacityHistory + [observation]).suffix(Self.rollingWindowMaxCount))

        let cleanValues = profile.capacityHistory.compactMap(\.usableWh.value).sorted()
        guard cleanValues.count >= Self.minCleanRidesForCapacity else {
            return true
        }

        // Slow rolling median over >= 30 clean-temperature rides
        let mid = cleanValues.count / 2
        let rollingMedian = cleanValues.count.isMultiple(of: 2)
            ? 0.5 * (cleanValues[mid - 1] + cleanValues[mid])
            : cleanValues[mid]

        let currentCount: Int = {
            if case .estimated(_, let n) = profile.usableCapacityWh.provenance { return n }
            return 0
        }()
        if currentCount >= 5, let prevMean = profile.usableCapacityWh.value {
            let z = abs(rollingMedian - prevMean) / max(sqrt(max(variance, 0)), Self.minSigmaCapacityWh)
            if z > Self.outlierSigmaLimit { return false }
        }

        let prevMean = profile.usableCapacityWh.value ?? rollingMedian
        let nextMean = currentCount == 0
            ? rollingMedian
            : (1.0 - Self.slowCapacityAlpha) * prevMean + Self.slowCapacityAlpha * rollingMedian
        let nextVar = currentCount == 0
            ? 0.0
            : (1.0 - Self.slowCapacityAlpha) * variance + Self.slowCapacityAlpha * (rollingMedian - prevMean) * (rollingMedian - nextMean)
        let nextCount = currentCount + 1

        profile.usableCapacityWh = .estimated(
            nextMean,
            confidence: Double(nextCount) / Double(nextCount + 10),
            sampleCount: nextCount
        )
        variance = max(0.0, nextVar)
        return true
    }

    private func circularMinuteDistance(_ a: Int, _ b: Int) -> Int {
        let diff = abs(a - b) % 1_440
        return min(diff, 1_440 - diff)
    }

    private func circularEMA(current: Int, observed: Int, alpha: Double) -> Int {
        var delta = observed - current
        if delta > 720 { delta -= 1_440 }
        if delta < -720 { delta += 1_440 }
        let updated = Int((Double(current) + alpha * Double(delta)).rounded()) % 1_440
        return updated < 0 ? updated + 1_440 : updated
    }

    private func tripWeekday(_ calendarWeekday: Int) -> TripWeekday {
        switch calendarWeekday {
        case 1: .sunday; case 2: .monday; case 3: .tuesday; case 4: .wednesday
        case 5: .thursday; case 6: .friday; default: .saturday
        }
    }
}
