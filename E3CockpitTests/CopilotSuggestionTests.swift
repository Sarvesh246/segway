import XCTest
@testable import E3Cockpit

final class CopilotSuggestionTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago") ?? .current
        return calendar
    }

    private func date(_ day: Int, _ hour: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour)) ?? .distantPast
    }

    private func situation(_ day: Int, _ hour: Int, place: CopilotPlaceKind = .unknown) -> CopilotSituation {
        CopilotSituation(now: date(day, hour), place: place, calendar: calendar)
    }

    private func store() throws -> CopilotHabitStore {
        let name = "suggestions.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        return CopilotHabitStore(defaults: defaults, calendar: calendar)
    }

    func testFourOpenersThatFitTheMoment() {
        // Monday morning versus Saturday dinner time.
        let morning = CopilotSuggestionEngine.openers(situation(14, 8), asks: [])
        let dinner = CopilotSuggestionEngine.openers(situation(19, 18), asks: [])
        XCTAssertEqual(morning.count, 4)
        XCTAssertEqual(morning.first?.topic, "classes")
        XCTAssertEqual(dinner.first?.topic, "food")
        XCTAssertFalse(morning.contains { $0.topic == "lock" }, "Nothing to lock while disconnected")
    }

    func testHabitsAtThisHourAndPlaceRiseToTheTop() {
        let asks = (7...11).map { day in
            CopilotAsk(topic: "nav:kroger", text: "navigate to kroger", date: date(day, 18),
                       place: .home, previous: nil, opener: true)
        }
        let evening = CopilotSuggestionEngine.openers(situation(14, 18, place: .home), asks: asks)
        XCTAssertEqual(evening.first?.text, "Navigate to Kroger")
    }

    func testFollowUpsUseModelIdeasThenTheRidersUsualNextStep() {
        let asks = (7...9).map { day in
            CopilotAsk(topic: "rides", text: "show my rides", date: date(day, 12),
                       place: .campus, previous: "range", opener: false)
        }
        let next = CopilotSuggestionEngine.followUps(
            topic: "range", proposed: ["Is Kroger in range?"], asked: ["Full scooter report"],
            asks: asks, situation: situation(14, 12))
        XCTAssertEqual(next.count, 3)
        XCTAssertEqual(next.first?.text, "Is Kroger in range?")
        XCTAssertEqual(next.dropFirst().first?.topic, "rides")
        XCTAssertFalse(next.contains { $0.text == "Full scooter report" || $0.topic == "range" })
    }

    func testHomeIsLearnedFromNights() throws {
        let store = try store()
        let dorm = GeoCoordinate(latitude: 30.6000, longitude: -96.3000)
        XCTAssertNil(store.coordinate(of: .home))
        for day in 7...9 { store.observe(dorm, at: date(day, 23)) }
        XCTAssertEqual(store.kind(of: dorm), .home)
        XCTAssertEqual(store.kind(of: CopilotHabitStore.campusCentre), .campus)
    }

    func testNextLineIsRemovedFromTheReply() {
        let parsed = CopilotReplyParser.split("You have **12 miles**.\nNEXT: Find food | Lock it | Where did I park?")
        XCTAssertEqual(parsed.text, "You have **12 miles**.")
        XCTAssertEqual(parsed.next, ["Find food", "Lock it", "Where did I park?"])
        XCTAssertTrue(CopilotReplyParser.split("Plain reply").next.isEmpty)
    }

    func testScooterGuideCarriesTheFactsCopilotTeachesFrom() {
        let guide = ScooterKnowledge.guide
        for fact in ["42 to 48 psi", "368 Wh", "14 throttle sensor", "STOP AT ONCE", "3 seconds to wake"] {
            XCTAssertTrue(guide.contains(fact), fact)
        }
        XCTAssertLessThan(guide.count, 16_000, "Sent with every question, so keep it tight")
    }

    func testWordsInsideOtherWordsDoNotTrigger() {
        XCTAssertNil(CopilotProvider.Intent("what's the weather"))
        XCTAssertNil(CopilotProvider.Intent("arrange my day"))
        XCTAssertEqual(CopilotProvider.Intent("where can I eat"), .food)
    }
}
