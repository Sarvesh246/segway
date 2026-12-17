import SwiftData
import XCTest
@testable import E3Cockpit

final class SegmentPerformanceStoreTests: XCTestCase {
    private let tz = TimeZone(identifier: "America/Chicago")!

    func testTimeRegimeClassificationCoversRushOffPeakAndWeekend() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        // Monday 08:00 -> weekdayRush
        let rush = cal.date(from: DateComponents(year: 2026, month: 10, day: 12, hour: 8, minute: 0))!
        XCTAssertEqual(TimeRegime.classify(date: rush, timeZone: tz), .weekdayRush)
        // Monday 10:20 -> weekdayOffPeak
        let offPeak = cal.date(from: DateComponents(year: 2026, month: 10, day: 12, hour: 10, minute: 20))!
        XCTAssertEqual(TimeRegime.classify(date: offPeak, timeZone: tz), .weekdayOffPeak)
        // Saturday 08:00 -> weekend
        let weekend = cal.date(from: DateComponents(year: 2026, month: 10, day: 17, hour: 8, minute: 0))!
        XCTAssertEqual(TimeRegime.classify(date: weekend, timeZone: tz), .weekend)
    }

    func testDismountInvariantAndRepeatedDeviationMemory() async throws {
        try await MainActor.run { [tz] in
            let container = try ModelContainer(for: SegmentStat.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            let store = SegmentPerformanceStore(modelContext: container.mainContext)
            let now = Date()

            store.applyZoneRule(.dismount, for: "quad_walk", at: now, timeZone: tz)
            for _ in 0..<5 {
                _ = store.observe(segmentHash: "quad_walk", at: now, timeZone: tz, observedSpeedMPH: 18.0, observedWhPerMile: 20.0)
            }
            let est = store.estimateOnMain(segmentHash: "quad_walk", at: now, timeZone: tz, fallbackSpeedMPH: 15.0, fallbackWhPerMile: 15.0)
            XCTAssertTrue(est.requiresDismount)
            XCTAssertLessThanOrEqual(est.speedMPH.value ?? 99, SegmentPerformanceStore.walkingSpeedMPH)
            XCTAssertEqual(est.confidenceTier, .medium)

            for _ in 0..<3 {
                store.recordDeviation(avoidedHash: "slow_path", chosenHash: "bike_lane", at: now, timeZone: tz)
            }
            let avoided = store.estimateOnMain(segmentHash: "slow_path", at: now, timeZone: tz, fallbackSpeedMPH: 15, fallbackWhPerMile: 15)
            let preferred = store.estimateOnMain(segmentHash: "bike_lane", at: now, timeZone: tz, fallbackSpeedMPH: 15, fallbackWhPerMile: 15)
            XCTAssertEqual(avoided.preferenceMultiplier, 1.35, accuracy: 0.001)
            XCTAssertEqual(preferred.preferenceMultiplier, 0.85, accuracy: 0.001)
        }
    }
}
