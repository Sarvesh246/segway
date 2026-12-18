import CoreLocation
import XCTest
@testable import E3Cockpit

final class TripLocationTests: XCTestCase {
    @MainActor func testRejectOldAndImpreciseFixes() async {
        func fix(_ accuracy: Double, _ age: TimeInterval) -> CLLocation {
            CLLocation(coordinate: .init(latitude: 30, longitude: -96), altitude: 0,
                       horizontalAccuracy: accuracy, verticalAccuracy: 10, timestamp: .now.addingTimeInterval(-age))
        }
        XCTAssertTrue(TripLocation.valid(fix(8, 2)))
        XCTAssertTrue(TripLocation.validForTracking(fix(25, 2)))
        XCTAssertFalse(TripLocation.validForTracking(fix(26, 2)))
        XCTAssertFalse(TripLocation.valid(fix(8, 60)))
        XCTAssertFalse(TripLocation.valid(fix(100, 2)))
        XCTAssertFalse(TripLocation.valid(fix(-1, 2)))
    }
}
