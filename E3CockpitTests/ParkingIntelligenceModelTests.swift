import SwiftData
import XCTest
@testable import E3Cockpit

final class ParkingIntelligenceModelTests: XCTestCase {
    func testObserveParkingOutlierGateAndFasterRackAlert() throws {
        let model = ParkingIntelligenceModel()
        let slowRack = ParkingSpot(
            id: "rack_slow",
            source: .tamu,
            coordinate: GeoCoordinate(latitude: 30.618, longitude: -96.336),
            name: "West Lot Rack",
            buildingFavoriteKey: "zach"
        )
        let fastRack = ParkingSpot(
            id: "rack_fast",
            source: .tamu,
            coordinate: GeoCoordinate(latitude: 30.619, longitude: -96.337),
            name: "Entrance Rack",
            buildingFavoriteKey: "zach",
            estimatedWalkDuration: .estimated(40, confidence: 0.5, sampleCount: 5)
        )
        let prohibited = ParkingSpot(
            id: "rack_banned",
            source: .tamu,
            coordinate: GeoCoordinate(latitude: 30.619, longitude: -96.338),
            name: "Banned"
        )
        prohibited.parkingRestriction = .prohibited

        var lockDuration: P3<TimeInterval> = .unavailable(reason: "none")
        var lockVar = 0.0
        var walkVar = 0.0
        for _ in 0..<5 {
            XCTAssertTrue(model.observeParking(
                spot: slowRack, lockSeconds: 45, walkSeconds: 180,
                lockDuration: &lockDuration, lockVariance: &lockVar, walkVariance: &walkVar
            ))
        }
        // Extreme 550s walk outlier > 2.5 sigma is rejected
        XCTAssertFalse(model.observeParking(
            spot: slowRack, lockSeconds: 45, walkSeconds: 550,
            lockDuration: &lockDuration, lockVariance: &lockVar, walkVariance: &walkVar
        ))
        XCTAssertEqual(slowRack.estimatedWalkDuration.value ?? 0, 180, accuracy: 0.1)

        let favorites = model.favoriteRacks(for: "ZACH", in: [slowRack, fastRack, prohibited])
        XCTAssertEqual(favorites.map(\.id), ["rack_slow", "rack_fast"])
        XCTAssertEqual(model.rankScore(for: prohibited, walkSeconds: 10, lockSeconds: 10, weights: TripTradeOffWeights()), .infinity)

        let alert = model.fasterRackAlert(
            currentSpot: slowRack,
            candidates: [slowRack, fastRack, prohibited],
            lockOverheads: ["rack_slow": lockDuration, "rack_fast": .estimated(30, confidence: 0.5, sampleCount: 5)],
            destinationKey: "zach"
        )
        XCTAssertEqual(alert?.suggestedSpotID, "rack_fast")
        XCTAssertGreaterThan(alert?.timeSavedSeconds ?? 0, 30)
    }
}
