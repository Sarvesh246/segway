import Foundation

@MainActor
struct ParkingRackRecommendation {
    let spot: ParkingSpot
    let distanceMeters: Double
    let walkDuration: ProvenancedValue<TimeInterval>
    let isBuildingFavorite: Bool
}
