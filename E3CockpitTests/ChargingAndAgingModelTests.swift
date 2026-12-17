import XCTest
@testable import E3Cockpit

final class ChargingAndAgingModelTests: XCTestCase {
    func testOvernightChargingWindowAndCleanTemperatureCapacityMedian() {
        let model = ChargingAndAgingModel()
        let tz = TimeZone(identifier: "America/Chicago")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let plugIn = cal.date(from: DateComponents(year: 2026, month: 10, day: 12, hour: 22, minute: 30))!
        let unplug = cal.date(from: DateComponents(year: 2026, month: 10, day: 13, hour: 7, minute: 0))!
        var windows: [ChargingWindow] = []
        model.observeChargingSession(plugIn: plugIn, unplug: unplug, peakSoCPercent: 90, startSoCPercent: 35, timeZone: tz, windows: &windows)
        XCTAssertEqual(windows.count, 1)
        XCTAssertLessThan(windows[0].endMinuteOfDay, windows[0].startMinuteOfDay)

        let profile = IntelligenceProfile()
        var variance = 0.0
        // Cold sag ride (5 C) must be rejected so cold sag never mimics permanent battery fade
        XCTAssertFalse(model.observeCapacity(
            measuredDeltaWh: 100, deltaSoCPercent: 40, chargeCycles: .measured(20, at: plugIn),
            ambientCelsius: 5.0, at: plugIn, profile: profile, variance: &variance
        ))

        // 30 clean-temperature rides at 320 Wh usable capacity (160 Wh over 50% SoC)
        for i in 0..<30 {
            let t = plugIn.addingTimeInterval(Double(i) * 86_400)
            XCTAssertTrue(model.observeCapacity(
                measuredDeltaWh: 160, deltaSoCPercent: 50, chargeCycles: .measured(20 + i, at: t),
                ambientCelsius: 22.0, at: t, profile: profile, variance: &variance
            ))
        }
        XCTAssertEqual(profile.capacityHistory.count, 30)
        XCTAssertEqual(profile.usableCapacityWh.value ?? 0, 320.0, accuracy: 0.1)
    }
}
