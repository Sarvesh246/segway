import XCTest
@testable import E3Cockpit

final class PersonalEnergyModelTests: XCTestCase {
    func testBaselineEMAUpdateAnd25SigmaGate() {
        let model = PersonalEnergyModel()
        var baselines = EnergyBaselines()
        var variance = 0.0

        // Drive prior = 15 Wh/mi; 0.8 * 15 + 0.2 * 20 = 16.0
        XCTAssertTrue(model.updateBaseline(observedWhPerMile: 20.0, mode: .drive, baselines: &baselines, variance: &variance))
        XCTAssertEqual(baselines[.drive].value ?? 0, 16.0, accuracy: 0.001)

        for _ in 0..<5 {
            XCTAssertTrue(model.updateBaseline(observedWhPerMile: 16.0, mode: .drive, baselines: &baselines, variance: &variance))
        }
        // Extreme 44 Wh/mi outlier rejected
        XCTAssertFalse(model.updateBaseline(observedWhPerMile: 44.0, mode: .drive, baselines: &baselines, variance: &variance))
    }

    func testSeasonalCurveReplacesStaticColdConstant() {
        let model = PersonalEnergyModel()
        let tz = TimeZone(identifier: "America/Chicago")!
        let winter = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 8))!

        // Unobserved -> static +1%/degF cold constant: 1 + 0.01 * (55 - 35) = 1.20
        let prior = model.seasonalFactor(at: winter, fahrenheit: 35, mode: .drive, bins: [], baselineWhPerMile: 15, timeZone: tz)
        XCTAssertEqual(prior.value ?? 0, 1.20, accuracy: 0.001)

        var bins: [SeasonalEnergyBin] = []
        for _ in 0..<10 {
            model.updateSeasonalBin(observedWhPerMile: 21.0, date: winter, fahrenheit: 35, windMPH: 5, mode: .drive, bins: &bins, timeZone: tz)
        }
        // Empirical ratio = 21 / 15 = 1.40; w = 10/15 -> 2/3 * 1.40 + 1/3 * 1.20 = 1.333
        let learned = model.seasonalFactor(at: winter, fahrenheit: 35, mode: .drive, bins: bins, baselineWhPerMile: 15, timeZone: tz)
        XCTAssertEqual(learned.value ?? 0, 1.333, accuracy: 0.01)
    }
}
