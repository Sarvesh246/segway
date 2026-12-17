import XCTest
@testable import E3Cockpit

final class RideMapTests: XCTestCase {
    @MainActor func testCockpitIsCloserThanOverview() {
        XCTAssertLessThan(RideMap.distance(for: 17), RideMap.distance(for: DesignSystem.MapStyle.zoom))
        let point = GeoCoordinate(latitude: 30.62, longitude: -96.31)
        XCTAssertEqual(point.mapPoint.latitude, point.latitude)
        XCTAssertEqual(point.mapPoint.longitude, point.longitude)
    }
}
