import Foundation
import XCTest
@testable import E3Cockpit

final class CopilotAssistantTests: XCTestCase {
    func testReplyMarkdownBecomesParagraphsAndLists() {
        let reply = "You have about **18 miles**.\n\n* **Typical:** 18.4\n- Cautious: 15.3\n2. Then charge"
        XCTAssertEqual(CopilotMarkdown.blocks(reply), [
            .paragraph("You have about **18 miles**."),
            .item(marker: "•", text: "**Typical:** 18.4"),
            .item(marker: "•", text: "Cautious: 15.3"),
            .item(marker: "2.", text: "Then charge")
        ])
        XCTAssertEqual(String(CopilotMarkdown.inline("**drive** mode").characters), "drive mode")
    }

    /// Opening Copilot from Home has no map fix, which used to read as "GPS unavailable".
    @MainActor
    func testLocationComesFromThePhoneWhenNoMapIsOpen() async {
        let fixture = TripFixture()
        let handlers = CopilotToolHandlers(ride: CockpitRide(), location: fixture)
        let result = await handlers.getCurrentLocation()
        XCTAssertTrue(result.available)
        XCTAssertEqual(result.latitude, fixture.start.latitude)
        XCTAssertEqual(result.source, "phone_gps")
    }

    @MainActor
    func testWakeRunsOnlyOnApprovalThenAnswersTheOriginalQuestion() async {
        let ride = CockpitRide()
        var wakes = 0
        var asked: [String] = []
        ride.copilotWake = { wakes += 1; return nil }
        let session = ride.copilot
        session.respond = { query in
            asked.append(query)
            var entry = CopilotEntry(message: .init(role: .assistant, text: "ok", createdAt: .now))
            if asked.count == 1 { entry.action = .wakeScooter; entry.followUp = query }
            return entry
        }
        session.ask("How far can I go?", ride: ride)
        while session.waiting { await Task.yield() }
        XCTAssertEqual(wakes, 0)

        session.resolve(session.entries[1], approved: true, ride: ride)
        while session.waiting { await Task.yield() }
        XCTAssertEqual(wakes, 1)
        XCTAssertEqual(asked.count, 2)
        XCTAssertTrue(asked[1].contains("How far can I go?"))
        XCTAssertNil(session.entries[1].action)

        session.reset()
        XCTAssertTrue(session.entries.isEmpty)
    }
}
