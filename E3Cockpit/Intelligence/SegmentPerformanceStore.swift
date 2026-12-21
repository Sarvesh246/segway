import Foundation
import SwiftData

enum TimeRegime: String, Codable, Sendable {
    case weekdayRush, weekdayOffPeak, weekend

    static func classify(date: Date, timeZone: TimeZone) -> TimeRegime {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let wd = TripWeekday.from(calendarWeekday: cal.component(.weekday, from: date))
        if wd == .saturday || wd == .sunday { return .weekend }
        let h = cal.component(.hour, from: date), m = cal.component(.minute, from: date)
        let mins = h * 60 + m
        let rush = (465...555).contains(mins) || (990...1080).contains(mins) || ((450...1080).contains(mins) && (m >= 45 || m <= 5))
        return rush ? .weekdayRush : .weekdayOffPeak
    }
}

enum SegmentConfidenceTier: String, Codable, Sendable {
    case none, low, medium, high
    init(sampleCount: Int) {
        switch sampleCount { case ...0: self = .none; case 1...2: self = .low; case 3...9: self = .medium; default: self = .high }
    }
}

struct SegmentEstimate: Sendable {
    let speedMPH: P3<Double>
    let whPerMile: P3<Double>
    let preferenceMultiplier: Double
    let requiresDismount: Bool
    var roughnessScore: Double? = nil
    var confidenceTier: SegmentConfidenceTier {
        SegmentConfidenceTier(sampleCount: min(speedMPH.sampleCountValue, whPerMile.sampleCountValue))
    }
}

@MainActor
protocol SegmentPerformanceProviding: Sendable {
    func estimate(segmentHash: String, at date: Date, timeZone: TimeZone, fallbackSpeedMPH: Double, fallbackWhPerMile: Double) -> SegmentEstimate
}

@MainActor
final class SegmentPerformanceStore: SegmentPerformanceProviding {
    static let walkingSpeedMPH = 3.0
    static let emaAlpha = 0.20
    static let outlierSigmaLimit = 2.5
    static let minGatingSamples = 5
    static let exactBucketThreshold = 3
    static let deviationPromotionThreshold = 3

    private struct BucketKey: Hashable { let hash: String; let weekday: Int; let tod: String }
    private struct DeviationPair: Hashable { let avoided: String; let chosen: String }

    private var statsByKey: [BucketKey: SegmentStat] = [:]
    private var deviationCounts: [DeviationPair: Int] = [:]
    private var modelContext: ModelContext?

    init(modelContext: ModelContext? = nil) {
        self.modelContext = modelContext
        if let modelContext, let existing = try? modelContext.fetch(FetchDescriptor<SegmentStat>()) {
            for stat in existing {
                statsByKey[BucketKey(hash: stat.segmentHash, weekday: stat.weekdayCode, tod: stat.timeOfDayCode)] = stat
            }
        }
    }

    func estimate(segmentHash: String, at date: Date, timeZone: TimeZone, fallbackSpeedMPH: Double, fallbackWhPerMile: Double) -> SegmentEstimate {
        estimateOnMain(segmentHash: segmentHash, at: date, timeZone: timeZone, fallbackSpeedMPH: fallbackSpeedMPH, fallbackWhPerMile: fallbackWhPerMile)
    }

    func estimateOnMain(segmentHash: String, at date: Date, timeZone: TimeZone, fallbackSpeedMPH: Double, fallbackWhPerMile: Double) -> SegmentEstimate {
        let (wd, tod) = Self.bucket(at: date, timeZone: timeZone)
        let matching = statsByKey.values.filter { $0.segmentHash == segmentHash }
        let dismount = matching.contains { $0.preferenceFlags.requiresDismount }
        let pref = matching.first(where: { $0.weekday == wd && $0.timeOfDay == tod })?.preferenceFlags.preference
            ?? matching.first(where: { $0.preferenceFlags.preference != .neutral })?.preferenceFlags.preference ?? .neutral
        let roughnessValues = matching.compactMap(\.roughnessScore)
        let avgRoughness: Double? = roughnessValues.isEmpty ? nil : roughnessValues.reduce(0, +) / Double(roughnessValues.count)
        let roughnessBias = (avgRoughness ?? 0) >= 0.55 ? 1.25 : 1.0
        let mult = Self.multiplier(for: pref) * roughnessBias
        let key = BucketKey(hash: segmentHash, weekday: wd.rawValue, tod: tod.rawValue)

        if let exact = statsByKey[key], exact.sampleCount >= Self.exactBucketThreshold {
            return makeEstimate(speed: exact.emaSpeedMPH, wh: exact.emaWhPerMile, multiplier: mult, dismount: dismount, roughness: exact.roughnessScore ?? avgRoughness)
        }
        let targetRegime = TimeRegime.classify(date: date, timeZone: timeZone)
        let similar = matching.filter { stat in
            guard stat.sampleCount > 0, let day = stat.weekday else { return false }
            let weekend = day == .saturday || day == .sunday
            // Buckets span both rush and off-peak hours, so weekdays also match on time of day.
            return targetRegime == .weekend ? weekend : (!weekend && stat.timeOfDay == tod)
        }
        if let pooled = Self.pool(similar) {
            return makeEstimate(speed: pooled.speed, wh: pooled.wh, multiplier: mult, dismount: dismount, roughness: avgRoughness)
        }
        if let pooled = Self.pool(matching.filter { $0.sampleCount > 0 }) {
            return makeEstimate(speed: pooled.speed, wh: pooled.wh, multiplier: mult, dismount: dismount, roughness: avgRoughness)
        }
        let capped = dismount ? min(fallbackSpeedMPH, Self.walkingSpeedMPH) : fallbackSpeedMPH
        return SegmentEstimate(speedMPH: .estimated(capped, confidence: 0, sampleCount: 0),
                               whPerMile: .estimated(fallbackWhPerMile, confidence: 0, sampleCount: 0),
                               preferenceMultiplier: mult, requiresDismount: dismount, roughnessScore: avgRoughness)
    }

    func observeRoughness(segmentHash: String, at date: Date, timeZone: TimeZone, score: Double) {
        guard score.isFinite else { return }
        let clamped = min(1.0, max(0.0, score))
        let (wd, tod) = Self.bucket(at: date, timeZone: timeZone)
        let key = BucketKey(hash: segmentHash, weekday: wd.rawValue, tod: tod.rawValue)
        let stat = statsByKey[key] ?? createStat(hash: segmentHash, weekday: wd, timeOfDay: tod, key: key)
        if let prev = stat.roughnessScore {
            stat.roughnessScore = (1 - Self.emaAlpha) * prev + Self.emaAlpha * clamped
        } else {
            stat.roughnessScore = clamped
        }
    }

    @discardableResult
    func observe(segmentHash: String, at date: Date, timeZone: TimeZone, observedSpeedMPH: Double?, observedWhPerMile: Double?) -> (accepted: Bool, outlierRejected: Bool) {
        let (wd, tod) = Self.bucket(at: date, timeZone: timeZone)
        let key = BucketKey(hash: segmentHash, weekday: wd.rawValue, tod: tod.rawValue)
        let speedInput = observedSpeedMPH.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let energyInput = observedWhPerMile.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        // Don't store empty rows when there is nothing to learn.
        guard speedInput != nil || energyInput != nil || statsByKey[key] != nil else { return (false, false) }
        let stat = statsByKey[key] ?? createStat(hash: segmentHash, weekday: wd, timeOfDay: tod, key: key)
        let dismount = stat.preferenceFlags.requiresDismount || statsByKey.values.contains { $0.segmentHash == segmentHash && $0.preferenceFlags.requiresDismount }
        if dismount { stat.preferenceFlags.requiresDismount = true }

        var anyAccepted = false, anyRejected = false
        if let rawSpeed = speedInput {
            let speed = dismount ? min(rawSpeed, Self.walkingSpeedMPH) : min(max(rawSpeed, 1.0), 25.0)
            if Self.applyEMA(observation: speed, mean: &stat.emaSpeedMPH, variance: &stat.speedVariance, count: stat.emaSpeedMPH.sampleCountValue, minSigma: 1.5) { anyAccepted = true } else { anyRejected = true }
        }
        if let rawWh = energyInput {
            let wh = min(max(rawWh, 3.0), 60.0)
            if Self.applyEMA(observation: wh, mean: &stat.emaWhPerMile, variance: &stat.whPerMileVariance, count: stat.emaWhPerMile.sampleCountValue, minSigma: 3.0) { anyAccepted = true } else { anyRejected = true }
        }
        if anyAccepted { stat.sampleCount += 1 }
        return (anyAccepted, anyRejected)
    }

    func recordDeviation(avoidedHash: String, chosenHash: String, at date: Date, timeZone: TimeZone) {
        guard avoidedHash != chosenHash else { return }
        let pair = DeviationPair(avoided: avoidedHash, chosen: chosenHash)
        let count = (deviationCounts[pair] ?? 0) + 1
        deviationCounts[pair] = count
        if count >= Self.deviationPromotionThreshold {
            setPreference(.avoid, for: avoidedHash, at: date, timeZone: timeZone)
            setPreference(.prefer, for: chosenHash, at: date, timeZone: timeZone)
        }
    }

    func setPreference(_ preference: SegmentPreferenceFlags.Preference, for segmentHash: String, at date: Date, timeZone: TimeZone) {
        let matching = statsByKey.values.filter { $0.segmentHash == segmentHash }
        if matching.isEmpty {
            let (wd, tod) = Self.bucket(at: date, timeZone: timeZone)
            createStat(hash: segmentHash, weekday: wd, timeOfDay: tod, key: BucketKey(hash: segmentHash, weekday: wd.rawValue, tod: tod.rawValue)).preferenceFlags.preference = preference
        } else {
            for stat in matching { stat.preferenceFlags.preference = preference }
        }
    }

    func applyZoneRule(_ rule: ParkingZoneRule, for segmentHash: String, at date: Date, timeZone: TimeZone) {
        let dismount = (rule == .dismount || rule == .noRide)
        let matching = statsByKey.values.filter { $0.segmentHash == segmentHash }
        if matching.isEmpty && dismount {
            let (wd, tod) = Self.bucket(at: date, timeZone: timeZone)
            createStat(hash: segmentHash, weekday: wd, timeOfDay: tod, key: BucketKey(hash: segmentHash, weekday: wd.rawValue, tod: tod.rawValue)).preferenceFlags.requiresDismount = true
        } else {
            for stat in matching {
                stat.preferenceFlags.requiresDismount = dismount
                if dismount, let v = stat.emaSpeedMPH.value, v > Self.walkingSpeedMPH {
                    stat.emaSpeedMPH = .estimated(Self.walkingSpeedMPH, confidence: Self.confidence(for: stat.sampleCount), sampleCount: stat.sampleCount)
                }
            }
        }
    }

    func reset(segmentHash: String? = nil) {
        if let segmentHash {
            for key in statsByKey.keys where key.hash == segmentHash { if let stat = statsByKey.removeValue(forKey: key) { modelContext?.delete(stat) } }
            deviationCounts = deviationCounts.filter { $0.key.avoided != segmentHash && $0.key.chosen != segmentHash }
        } else {
            for stat in statsByKey.values { modelContext?.delete(stat) }
            statsByKey.removeAll(); deviationCounts.removeAll()
        }
    }

    func allEstimates(at date: Date, timeZone: TimeZone, fallbackSpeedMPH: Double, fallbackWhPerMile: Double) -> [String: SegmentEstimate] {
        Dictionary(uniqueKeysWithValues: Set(statsByKey.keys.map(\.hash)).map {
            ($0, estimateOnMain(segmentHash: $0, at: date, timeZone: timeZone, fallbackSpeedMPH: fallbackSpeedMPH, fallbackWhPerMile: fallbackWhPerMile))
        })
    }

    private func createStat(hash: String, weekday: TripWeekday, timeOfDay: SegmentTimeOfDay, key: BucketKey) -> SegmentStat {
        let stat = SegmentStat(segmentHash: hash, weekday: weekday, timeOfDay: timeOfDay)
        statsByKey[key] = stat; modelContext?.insert(stat); return stat
    }

    private func makeEstimate(speed: P3<Double>, wh: P3<Double>, multiplier: Double, dismount: Bool, roughness: Double? = nil) -> SegmentEstimate {
        SegmentEstimate(speedMPH: speed.map { dismount ? min($0, Self.walkingSpeedMPH) : $0 }, whPerMile: wh, preferenceMultiplier: multiplier, requiresDismount: dismount, roughnessScore: roughness)
    }

    private static func bucket(at date: Date, timeZone: TimeZone) -> (TripWeekday, SegmentTimeOfDay) {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let wd = TripWeekday.from(calendarWeekday: cal.component(.weekday, from: date))
        let tod: SegmentTimeOfDay = switch cal.component(.hour, from: date) { case 0..<6: .overnight; case 6..<12: .morning; case 12..<18: .afternoon; default: .evening }
        return (wd, tod)
    }

    private static func pool(_ stats: [SegmentStat]) -> (speed: P3<Double>, wh: P3<Double>)? {
        guard stats.contains(where: { $0.sampleCount > 0 }) else { return nil }
        let sStats = stats.filter { $0.emaSpeedMPH.value != nil }, wStats = stats.filter { $0.emaWhPerMile.value != nil }
        let sCount = sStats.reduce(0) { $0 + $1.sampleCount }, wCount = wStats.reduce(0) { $0 + $1.sampleCount }
        let sVal = sStats.reduce(0.0) { $0 + ($1.emaSpeedMPH.value ?? 0) * Double($1.sampleCount) }
        let wVal = wStats.reduce(0.0) { $0 + ($1.emaWhPerMile.value ?? 0) * Double($1.sampleCount) }
        let speedP: P3<Double> = sCount > 0 ? .estimated(sVal / Double(sCount), confidence: confidence(for: sCount), sampleCount: sCount) : .unavailable(reason: "No speed samples")
        let whP: P3<Double> = wCount > 0 ? .estimated(wVal / Double(wCount), confidence: confidence(for: wCount), sampleCount: wCount) : .unavailable(reason: "No energy samples")
        return (speedP, whP)
    }

    private static func multiplier(for pref: SegmentPreferenceFlags.Preference) -> Double {
        switch pref { case .prefer: 0.85; case .neutral: 1.0; case .avoid: 1.35 }
    }

    private static func confidence(for count: Int) -> Double { Double(count) / Double(count + 5) }

    private static func applyEMA(observation x: Double, mean: inout P3<Double>, variance: inout P3<Double>,
                                 count: Int, minSigma: Double) -> Bool {
        guard count > 0, let prevMean = mean.value else {
            mean = .estimated(x, confidence: confidence(for: 1), sampleCount: 1)
            variance = .estimated(0, confidence: confidence(for: 1), sampleCount: 1)
            return true
        }
        let prevVar = variance.value ?? 0
        if count >= minGatingSamples, abs(x - prevMean) / max(sqrt(max(prevVar, 0)), minSigma) > outlierSigmaLimit { return false }
        let nextMean = (1 - emaAlpha) * prevMean + emaAlpha * x
        let nextVar = (1 - emaAlpha) * prevVar + emaAlpha * (x - prevMean) * (x - nextMean)
        let n = count + 1
        mean = .estimated(nextMean, confidence: confidence(for: n), sampleCount: n)
        variance = .estimated(max(0, nextVar), confidence: confidence(for: n), sampleCount: n)
        return true
    }
}

private extension TripWeekday {
    static func from(calendarWeekday: Int) -> TripWeekday {
        switch calendarWeekday { case 1: .sunday; case 2: .monday; case 3: .tuesday; case 4: .wednesday; case 5: .thursday; case 6: .friday; default: .saturday }
    }
}

private extension ProvenancedValue {
    var sampleCountValue: Int { if case .estimated(_, let count) = provenance { return count }; return 0 }
}
