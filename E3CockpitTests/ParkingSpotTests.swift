import Foundation
import SwiftData
import XCTest
@testable import E3Cockpit

final class ParkingSpotTests: XCTestCase {
    func testSwiftDataRoundTripKeepsSourceAndWalkEstimate() async throws {
        try await MainActor.run {
            let container = try ModelContainer(
                for: ParkingSpot.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            )
            let coordinate = GeoCoordinate(latitude: 30.62, longitude: -96.34)
            let walk: ProvenancedValue<TimeInterval> = .estimated(120, confidence: 0.8, sampleCount: 3)
            let spot = ParkingSpot(
                id: "osm/node/8502687913", source: .osm, coordinate: coordinate,
                localPhotoFilename: "rack.jpg", buildingFavoriteKey: "engineering",
                estimatedWalkDuration: walk, zoneRule: .dismount
            )
            container.mainContext.insert(spot)
            try container.mainContext.save()

            let saved = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<ParkingSpot>()).first)
            XCTAssertEqual(saved.id, spot.id)
            XCTAssertEqual(saved.source, .osm)
            XCTAssertEqual(saved.coordinate, coordinate)
            XCTAssertEqual(saved.estimatedWalkDuration, walk)
            XCTAssertEqual(saved.zoneRule, .dismount)
            XCTAssertEqual(saved.localPhotoFilename, "rack.jpg")
            XCTAssertEqual(saved.buildingFavoriteKey, "engineering")
        }
    }
}
