import XCTest
@testable import E3Cockpit

final class ScooterDiscoveryTests: XCTestCase {
    private let serial = "TEST0000001234"

    func testSerialBeatsGenericDeviceAndMatchesEitherName() {
        let generic = DiscoveredScooter(id: UUID(), localName: "Ninebot")
        let advertised = DiscoveredScooter(id: UUID(), localName: serial.lowercased())
        let cached = DiscoveredScooter(id: UUID(), localName: "Custom", peripheralName: serial)
        for match in [advertised, cached] {
            let found = DiscoveredScooter.preferred(in: [generic, match], serial: serial, savedName: nil, savedID: nil)
            XCTAssertEqual(found, match)
        }
    }

    func testUncertainMatchesRequireSelection() {
        let one = DiscoveredScooter(id: UUID(), localName: serial)
        let two = DiscoveredScooter(id: UUID(), localName: serial)
        let unknown = DiscoveredScooter(id: UUID(), hasService: true)
        XCTAssertTrue(unknown.resemblesScooter)
        XCTAssertEqual(unknown.handshakeName(fallback: Data(serial.utf8)), Data(serial.utf8))
        XCTAssertNil(DiscoveredScooter.preferred(in: [unknown], serial: serial, savedName: nil, savedID: nil))
        XCTAssertNil(DiscoveredScooter.preferred(in: [one, two], serial: serial, savedName: nil, savedID: nil))
        XCTAssertEqual(DiscoveredScooter.preferred(in: [one, two], serial: serial, savedName: nil, savedID: two.id), two)
    }

    func testAdvertisedCasePreservedAndUnrelatedDeviceIgnored() {
        let custom = DiscoveredScooter(id: UUID(), localName: "My Ride", peripheralName: "Old name")
        let other = DiscoveredScooter(id: UUID(), localName: "Headphones")
        XCTAssertFalse(other.resemblesScooter)
        XCTAssertEqual(custom.handshakeName(fallback: Data()), Data("My Ride".utf8))
        XCTAssertNil(DiscoveredScooter.preferred(in: [other, custom], serial: serial, savedName: nil, savedID: nil))
        XCTAssertEqual(DiscoveredScooter.preferred(in: [other, custom], serial: serial, savedName: "my ride", savedID: nil), custom)
    }
}
