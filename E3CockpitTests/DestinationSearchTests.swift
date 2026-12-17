import XCTest
@testable import E3Cockpit

final class DestinationSearchTests: XCTestCase {
    @MainActor func testOptionalReturnDoesNotDuplicateHome() {
        let home = GeoCoordinate(latitude: 30.6, longitude: -96.3)
        let stop = StopNode(title: "Library", coordinate: .init(latitude: 30.61, longitude: -96.31))
        let round = DestinationSearch.stops([stop], from: home, returning: true)
        XCTAssertEqual(round.last?.coordinate, home)
        XCTAssertEqual(DestinationSearch.stops(round, from: home, returning: true).count, 2)
        XCTAssertEqual(DestinationSearch.stops([stop], from: home, returning: false).count, 1)
    }
}
