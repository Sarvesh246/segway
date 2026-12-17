import Foundation
import SwiftData

struct GeoCoordinate: Codable, Equatable, Sendable {
    var latitude: Double
    var longitude: Double

    var isValid: Bool {
        (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }

    func distance(to other: Self) -> Double {
        let radians = Double.pi / 180
        let latitudeDelta = (other.latitude - latitude) * radians
        let longitudeDelta = (other.longitude - longitude) * radians
        let a = pow(sin(latitudeDelta / 2), 2)
            + cos(latitude * radians) * cos(other.latitude * radians) * pow(sin(longitudeDelta / 2), 2)
        return 6_371_008.8 * 2 * asin(sqrt(min(1, max(0, a))))
    }
}

enum ParkingSource: String, Codable, Sendable {
    case tamu, osm, user
}

enum ParkingZoneRule: String, Codable, Sendable {
    case unknown, unrestricted, dismount, noRide
}

enum ParkingRestriction: String, Codable, Sendable {
    case publicAccess, conditional, prohibited
}

@Model
final class ParkingSpot {
    /// Use the source-qualified fixture ID for imported spots and a UUID for local spots.
    @Attribute(.unique) var id: String
    var source: ParkingSource
    var name: String?
    var coordinate: GeoCoordinate
    var capacity: Int?
    var rackType: String?
    var isCovered: Bool?
    var localPhotoFilename: String?
    @Attribute(.externalStorage) var localPhotoData: Data?
    var nearbyBuildingKey: String?
    var buildingFavoriteKey: String?
    var walkDestinationKey: String?
    var estimatedWalkDuration: ProvenancedValue<TimeInterval>
    var zoneRule: ParkingZoneRule
    var parkingRestriction: ParkingRestriction?
    var importAliases: [String]?
    var coordinateBeforeCorrection: GeoCoordinate?
    var isHidden: Bool?

    init(
        id: String, source: ParkingSource, coordinate: GeoCoordinate, name: String? = nil,
        capacity: Int? = nil, rackType: String? = nil, isCovered: Bool? = nil,
        localPhotoFilename: String? = nil, buildingFavoriteKey: String? = nil,
        estimatedWalkDuration: ProvenancedValue<TimeInterval> = .unavailable(reason: "No walk estimate"),
        zoneRule: ParkingZoneRule = .unknown
    ) {
        self.id = id
        self.source = source
        self.coordinate = coordinate
        self.name = name
        self.capacity = capacity
        self.rackType = rackType
        self.isCovered = isCovered
        self.localPhotoFilename = localPhotoFilename
        self.buildingFavoriteKey = buildingFavoriteKey
        self.estimatedWalkDuration = estimatedWalkDuration
        self.zoneRule = zoneRule
    }
}
