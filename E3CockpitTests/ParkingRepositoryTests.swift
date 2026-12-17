import Foundation
import SwiftData
import XCTest
@testable import E3Cockpit

final class ParkingRepositoryTests: XCTestCase {
    func testBundledSeedCoversAllFiveBuildingsAndCanBeReimported() async throws {
        try await MainActor.run {
            let repository = ParkingRepository(container: try Self.container())
            let count = try repository.importBundledSeed()
            XCTAssertGreaterThan(count, 200)
            XCTAssertEqual(try repository.importBundledSeed(), 0)
            XCTAssertEqual(try repository.racks().count, count)
            let keys = try repository.racks().compactMap(\.nearbyBuildingKey)
            XCTAssertEqual(Set(keys), ["hullabaloo-hall", "zachry-engineering", "msc", "evans-library", "student-rec-center"])
        }
    }

    func testImportsDeduplicateWithinTwelveMetersAndPreserveCorrectionsAndDeletion() async throws {
        try await MainActor.run {
            let container = try Self.container()
            let repository = ParkingRepository(container: container)
            let seed = Data(#"""
            {"type":"FeatureCollection","features":[
              {"type":"Feature","geometry":{"type":"Point","coordinates":[-96.34,30.62]},
               "properties":{"source":"tamu","id":"tamu/1"}}
            ]}
            """#.utf8)
            let live = Data(#"""
            {"elements":[
              {"type":"node","id":1,"lat":30.62010,"lon":-96.34,"tags":{"amenity":"bicycle_parking","capacity":"8"}},
              {"type":"node","id":2,"lat":30.62023,"lon":-96.34,"tags":{"amenity":"bicycle_parking"}}
            ]}
            """#.utf8)
            XCTAssertEqual(try repository.importGeoJSON(seed), 1)
            XCTAssertEqual(try repository.importOverpassJSON(live), 1)
            XCTAssertEqual(try repository.rack(id: "osm/node/1").id, "tamu/1")
            let corrected = GeoCoordinate(latitude: 30.621, longitude: -96.34)
            try repository.correctCoordinates(for: "tamu/1", to: corrected)
            try repository.setBuildingFavorite(" MSC ", for: "tamu/1")
            try repository.setZoneRule(.dismount, for: "tamu/1")

            let reopened = ParkingRepository(container: container)
            XCTAssertEqual(try reopened.importOverpassJSON(live), 0)
            let saved = try reopened.rack(id: "osm/node/1")
            XCTAssertEqual(saved.coordinate, corrected)
            XCTAssertEqual(saved.capacity, 8)
            XCTAssertEqual(saved.buildingFavoriteKey, "msc")
            XCTAssertEqual(saved.zoneRule, .dismount)

            try reopened.deleteRack(id: "tamu/1")
            XCTAssertEqual(try reopened.importGeoJSON(seed), 0)
            XCTAssertEqual(try reopened.importOverpassJSON(live), 0)
            XCTAssertEqual(try reopened.racks().map(\.id), ["osm/node/2"])
        }
    }

    func testUserCanAddUpdateAndDeleteRackAndLocalPhoto() async throws {
        try await MainActor.run {
            let container = try Self.container()
            let repository = ParkingRepository(container: container)
            let coordinate = GeoCoordinate(latitude: 30.62, longitude: -96.34)
            let rack = try repository.addRack(at: coordinate, name: "New rack")
            XCTAssertEqual(rack.source, .user)
            XCTAssertThrowsError(try repository.addRack(at: coordinate))
            let image = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGOQCNIEAAEZAJRjs2zTAAAAAElFTkSuQmCC"))
            try repository.attachPhoto(image, filename: "rack.png", to: rack.id)
            try repository.setZoneRule(.noRide, for: rack.id)
            let reopened = ParkingRepository(container: container)
            XCTAssertEqual(try reopened.rack(id: rack.id).localPhotoData, image)
            XCTAssertEqual(try reopened.rack(id: rack.id).localPhotoFilename, "rack.png")
            XCTAssertEqual(try reopened.rack(id: rack.id).zoneRule, .noRide)
            try reopened.attachPhoto(nil, to: rack.id)
            XCTAssertNil(try reopened.rack(id: rack.id).localPhotoData)
            try reopened.deleteRack(id: rack.id)
            XCTAssertThrowsError(try reopened.rack(id: rack.id))
        }
    }

    func testRecommendationsRespectAccessFavoritesWalkEstimatesAndDistance() async throws {
        try await MainActor.run {
            let repository = ParkingRepository(container: try Self.container())
            let destination = GeoCoordinate(latitude: 30.62, longitude: -96.34)
            let near = try repository.addRack(at: destination)
            let favorite = try repository.addRack(at: GeoCoordinate(latitude: 30.621, longitude: -96.34))
            let noRide = try repository.addRack(at: GeoCoordinate(latitude: 30.6202, longitude: -96.34))
            _ = try repository.addRack(at: GeoCoordinate(latitude: 30.64, longitude: -96.34))
            try repository.setZoneRule(.noRide, for: noRide.id)
            try repository.setBuildingFavorite("msc", for: favorite.id)
            try repository.setBuildingFavorite("msc", for: noRide.id)
            XCTAssertEqual(try repository.recommendRacks(near: destination, buildingKey: "msc").first?.spot.id, favorite.id)
            XCTAssertEqual(try repository.recommendRacks(near: destination, buildingKey: "msc", preferFavorites: false).first?.spot.id, near.id)
            let estimate: ProvenancedValue<TimeInterval> = .estimated(900, confidence: 0.9, sampleCount: 3)
            try repository.setWalkEstimate(estimate, to: "msc", for: near.id)
            let privateRack = Data(#"""
            {"elements":[{"type":"node","id":1,"lat":30.6205,"lon":-96.34,
             "tags":{"amenity":"bicycle_parking","access":"private"}}]}
            """#.utf8)
            try repository.importOverpassJSON(privateRack)
            let recommendations = try repository.recommendRacks(near: destination, buildingKey: "msc")
            XCTAssertEqual(recommendations.map(\.spot.id), [favorite.id, near.id, noRide.id])
            XCTAssertEqual(recommendations[1].walkDuration, estimate)
            XCTAssertEqual(try repository.recommendRacks(near: destination, buildingKey: "msc", preferFavorites: false).first?.spot.id, favorite.id)
            let otherBuilding = try repository.recommendRacks(near: destination, buildingKey: "zachry-engineering")
            XCTAssertEqual(otherBuilding.first?.spot.id, near.id)
            XCTAssertEqual(otherBuilding.first?.walkDuration.provenance, .estimated(confidence: 0.35, sampleCount: 0))
        }
    }

    @MainActor
    private static func container() throws -> ModelContainer {
        try ModelContainer(for: ParkingSpot.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }
}
