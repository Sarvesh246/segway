import Foundation

struct E3BackupArchive: Codable, Sendable {
    static let currentSchemaVersion = 2
    static let supportedSchemaVersions = 1...2

    struct TripTemplateDTO: Codable, Sendable {
        var id: UUID
        var name: String
        var origin: GeoCoordinate?
        var stops: [StopNode]
        var preferredRideMode: RideMode?
        var isPreferred: Bool
    }

    struct VenueBindingDTO: Codable, Sendable {
        var id: UUID
        var matchField: VenueMatchField
        var matchText: String
        var coordinate: GeoCoordinate
        var preferredRackID: String?
    }

    struct ProfileDTO: Codable, Sendable {
        var id: UUID
        var energyBaselines: EnergyBaselines
        var usableCapacityWh: ProvenancedValue<Double>
        var capacityHistory: [CapacityObservation]
        var seasonalEnergyBins: [SeasonalEnergyBin]
        var prepOverhead: ProvenancedValue<TimeInterval>
        var exitOverhead: ProvenancedValue<TimeInterval>
        var routines: [LearnedRoutine]
        var tradeOffWeights: TripTradeOffWeights?
        var adaptiveReserve: AdaptiveReserveParameters?
        var chargingWindows: [ChargingWindow]
        /// Added in version 2.
        var learningVarianceData: Data? = nil
    }

    struct TripRecordDTO: Codable, Sendable {
        var id: UUID
        var rideStartedAt: Date
        var predicted: TripMetrics
        var actual: TripMetrics
        var distanceMiles: ProvenancedValue<Double>?
        var hashedSegmentIDs: [String]
        var weather: RideWeather?
        var rideMode: ProvenancedValue<RideMode>
        var context: TripContext
        var parkingSpotID: String?
        var lockDuration: ProvenancedValue<TimeInterval>
        var walkDuration: ProvenancedValue<TimeInterval>
        var visitedPlaceIDs: [String]
    }

    struct ParkingSpotDTO: Codable, Sendable {
        var id: String
        var source: ParkingSource
        var name: String?
        var coordinate: GeoCoordinate
        var capacity: Int?
        var rackType: String?
        var isCovered: Bool?
        var localPhotoFilename: String?
        var localPhotoData: Data?
        var nearbyBuildingKey: String?
        var buildingFavoriteKey: String?
        var walkDestinationKey: String?
        var estimatedWalkDuration: ProvenancedValue<TimeInterval>
        var zoneRule: ParkingZoneRule
        var parkingRestriction: ParkingRestriction?
        var importAliases: [String]?
        var coordinateBeforeCorrection: GeoCoordinate?
        var isHidden: Bool?
    }

    struct SegmentStatDTO: Codable, Sendable {
        var segmentHash: String
        var weekdayCode: Int
        var timeOfDayCode: String
        var emaSpeedMPH: ProvenancedValue<Double>
        var emaWhPerMile: ProvenancedValue<Double>
        var sampleCount: Int
        var speedVariance: ProvenancedValue<Double>
        var whPerMileVariance: ProvenancedValue<Double>
        var preferenceFlags: SegmentPreferenceFlags
    }

    var schemaVersion: Int = currentSchemaVersion
    var exportedAt: Date = .now
    var profiles: [ProfileDTO]
    var tripRecords: [TripRecordDTO]
    var parkingSpots: [ParkingSpotDTO]
    var segmentStats: [SegmentStatDTO]
    /// Added in version 2; older backups omit them.
    var tripTemplates: [TripTemplateDTO]? = nil
    var venueBindings: [VenueBindingDTO]? = nil
}
