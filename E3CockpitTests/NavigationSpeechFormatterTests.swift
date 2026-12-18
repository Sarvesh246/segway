import XCTest
@testable import E3Cockpit

final class NavigationSpeechFormatterTests: XCTestCase {
    func testExpandsCommonStreetSuffixes() {
        XCTAssertEqual(
            NavigationSpeechFormatter.format("Turn right onto University Dr"),
            "Turn right onto University Drive"
        )
        XCTAssertEqual(
            NavigationSpeechFormatter.format("Continue onto College Ave."),
            "Continue onto College Avenue."
        )
        XCTAssertEqual(
            NavigationSpeechFormatter.format("Turn left onto Texas Blvd, then Main St"),
            "Turn left onto Texas Boulevard, then Main Street"
        )
        XCTAssertEqual(
            NavigationSpeechFormatter.format("Take Oak Rd to Pine Ln and Cedar Ct"),
            "Take Oak Road to Pine Lane and Cedar Court"
        )
        XCTAssertEqual(
            NavigationSpeechFormatter.format("Head onto Park Pkwy, near Market Sq"),
            "Head onto Park Parkway, near Market Square"
        )
    }

    func testExpandsDirectionalsAndDistinguishesSaintFromStreet() {
        XCTAssertEqual(
            NavigationSpeechFormatter.format("In 300 ft, turn right onto N University Dr"),
            "In 300 feet, turn right onto North University Drive"
        )
        XCTAssertEqual(
            NavigationSpeechFormatter.format("Turn left onto Main St NW"),
            "Turn left onto Main Street Northwest"
        )
        XCTAssertEqual(
            NavigationSpeechFormatter.format("Continue on St. Charles Ave"),
            "Continue on Saint Charles Avenue"
        )
    }

    func testExpandsRoutesAndCleansSpacing() {
        XCTAssertEqual(
            NavigationSpeechFormatter.format("Take I-35 north toward US-101  ."),
            "Take Interstate 35 north toward U.S. 101."
        )
        XCTAssertEqual(
            NavigationSpeechFormatter.format("Keep right onto George Bush Dr E"),
            "Keep right onto George Bush Drive East"
        )
        XCTAssertEqual(NavigationSpeechFormatter.format("   "), "")
    }
}
