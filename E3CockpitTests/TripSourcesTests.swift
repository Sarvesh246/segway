import XCTest
@testable import E3Cockpit

final class TripSourcesTests: XCTestCase {
    @MainActor func testCalendarDenialDoesNotCreateAPlan() async throws {
        let fixture = TripFixture()
        fixture.denyCalendar = true
        let ride = CockpitRide()
        let provider = try fixture.connected(ride)
        let reply = try await provider.reply(CopilotSession.prompts[1])
        XCTAssertEqual(reply.message.text, "Calendar denied")
        XCTAssertNil(reply.message.itinerary)
        XCTAssertTrue(provider.routes.isEmpty)
    }

    @MainActor func testMissingConfigurationLeavesParkingAvailable() async throws {
        let fixture = TripFixture()
        fixture.configurationError = TripSources.Missing("Missing API key")
        let ride = CockpitRide()
        let provider = try fixture.connected(ride)
        let answer = try await provider.reply(CopilotSession.prompts[0])
        XCTAssertEqual(answer.message.text, "Missing API key")
        let parking = try await provider.reply(CopilotSession.prompts[2])
        XCTAssertNil(parking.message.itinerary)
        XCTAssertTrue(parking.message.text.contains("No saved parking"))
    }

    @MainActor func testNoKeyFailsBeforeAccessRequests() async {
        let sources = TripSources(client: GoogleTripClient(key: ""))
        XCTAssertThrowsError(try sources.checkConfiguration())
    }
}
