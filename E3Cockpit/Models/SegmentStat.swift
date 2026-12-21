import Foundation
import SwiftData

/// ISO weekday numbers. Calendar weekday values must be converted at the engine boundary.
enum TripWeekday: Int, Codable, CaseIterable, Sendable {
    case monday = 1, tuesday, wednesday, thursday, friday, saturday, sunday
}

/// Local-time buckets with boundaries at midnight, 06:00, 12:00, and 18:00.
enum SegmentTimeOfDay: String, Codable, CaseIterable, Sendable {
    case overnight, morning, afternoon, evening
}

struct SegmentPreferenceFlags: Codable, Equatable, Sendable {
    enum Preference: String, Codable, Sendable {
        case neutral, prefer, avoid
    }

    var preference: Preference = .neutral
    var requiresDismount: Bool = false
}

@Model
final class SegmentStat {
    #Unique<SegmentStat>([\.segmentHash, \.weekdayCode, \.timeOfDayCode])

    private(set) var segmentHash: String
    private(set) var weekdayCode: Int
    private(set) var timeOfDayCode: String
    var emaSpeedMPH: ProvenancedValue<Double>
    var emaWhPerMile: ProvenancedValue<Double>
    var sampleCount: Int
    var speedVariance: ProvenancedValue<Double>
    var whPerMileVariance: ProvenancedValue<Double>
    var preferenceFlags: SegmentPreferenceFlags
    var roughnessScore: Double? = nil

    var weekday: TripWeekday? { TripWeekday(rawValue: weekdayCode) }
    var timeOfDay: SegmentTimeOfDay? { SegmentTimeOfDay(rawValue: timeOfDayCode) }

    init(
        segmentHash: String, weekday: TripWeekday, timeOfDay: SegmentTimeOfDay,
        emaSpeedMPH: ProvenancedValue<Double> = .unavailable(reason: "No speed samples"),
        emaWhPerMile: ProvenancedValue<Double> = .unavailable(reason: "No energy samples"),
        sampleCount: Int = 0,
        speedVariance: ProvenancedValue<Double> = .unavailable(reason: "No speed variance"),
        whPerMileVariance: ProvenancedValue<Double> = .unavailable(reason: "No energy variance"),
        preferenceFlags: SegmentPreferenceFlags = SegmentPreferenceFlags()
    ) {
        self.segmentHash = segmentHash
        self.weekdayCode = weekday.rawValue
        self.timeOfDayCode = timeOfDay.rawValue
        self.emaSpeedMPH = emaSpeedMPH
        self.emaWhPerMile = emaWhPerMile
        self.sampleCount = sampleCount
        self.speedVariance = speedVariance
        self.whPerMileVariance = whPerMileVariance
        self.preferenceFlags = preferenceFlags
    }
}
