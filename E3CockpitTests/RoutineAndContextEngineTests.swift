import XCTest
@testable import E3Cockpit

final class RoutineAndContextEngineTests: XCTestCase {
    func testWeekdayPromotionContextClassificationDismissAndEdit() {
        let engine = RoutineAndContextEngine()
        let tz = TimeZone(identifier: "America/Chicago")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let templateID = UUID()
        var routines: [LearnedRoutine] = []

        // 3 Monday morning departures at ~08:15 promote the routine
        for week in 0..<3 {
            let date = cal.date(from: DateComponents(year: 2026, month: 10, day: 5 + week * 7, hour: 8, minute: 15))!
            engine.recordDeparture(at: date, timeZone: tz, templateID: templateID, name: "Morning Commute", routines: &routines)
        }
        XCTAssertEqual(routines.count, 1)
        XCTAssertEqual(engine.dayPattern(for: routines[0]), .weekday)

        let queryDate = cal.date(from: DateComponents(year: 2026, month: 10, day: 26, hour: 8, minute: 20))!
        let ctx = engine.classifyContext(at: queryDate, timeZone: tz, templateID: templateID, routines: routines)
        XCTAssertEqual(ctx.purpose, .commute)

        let ranked = engine.suggestions(at: queryDate, timeZone: tz, context: ctx, routines: routines)
        XCTAssertEqual(ranked.count, 1)
        XCTAssertGreaterThan(ranked[0].score, 0.8)

        var dismissed: Set<UUID> = []
        engine.dismissSuggestion(id: routines[0].id, dismissedIDs: &dismissed)
        XCTAssertTrue(engine.suggestions(at: queryDate, timeZone: tz, context: ctx, routines: routines, dismissedIDs: dismissed).isEmpty)

        XCTAssertTrue(engine.editRoutine(id: routines[0].id, name: "Campus 8:30", departureMinuteOfDay: 510, routines: &routines))
        XCTAssertEqual(routines[0].name, "Campus 8:30")
        XCTAssertEqual(routines[0].typicalDepartureMinuteOfDay.value, 510)
    }
}
