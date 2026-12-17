import XCTest
@testable import E3Cockpit

final class DeparturePrepModelTests: XCTestCase {
    func testPrepExitOutlierGatingAndDepartureAlert() {
        let model = DeparturePrepModel()
        let profile = IntelligenceProfile()
        var prepVar = 0.0
        var exitVar = 0.0

        for _ in 0..<5 {
            XCTAssertTrue(model.updatePrepOverhead(observedSeconds: 180, profile: profile, variance: &prepVar))
            XCTAssertTrue(model.updateExitOverhead(observedSeconds: 60, profile: profile, variance: &exitVar))
        }
        // Extreme 850s outlier rejected after 5 steady samples
        XCTAssertFalse(model.updatePrepOverhead(observedSeconds: 850, profile: profile, variance: &prepVar))
        XCTAssertEqual(profile.prepOverhead.value ?? 0, 180, accuracy: 0.1)
        XCTAssertEqual(profile.exitOverhead.value ?? 0, 60, accuracy: 0.1)

        let latestDeparture = Date(timeIntervalSince1970: 1_760_000_000)
        let wheelRoll = model.recommendedWheelRoll(latestDeparture: latestDeparture, prepOverhead: profile.prepOverhead)
        XCTAssertEqual(wheelRoll.value?.timeIntervalSince1970 ?? 0, latestDeparture.addingTimeInterval(-180).timeIntervalSince1970, accuracy: 0.1)

        let alert = model.departureAlert(
            latestDeparture: latestDeparture,
            originKey: "home",
            prepOverhead: profile.prepOverhead,
            exitOverhead: profile.exitOverhead,
            walkOverhead: .estimated(30, confidence: 0.5, sampleCount: 5)
        )
        XCTAssertEqual(alert.totalOverheadSeconds.value ?? 0, 270, accuracy: 0.1)
        XCTAssertEqual(alert.startGettingReadyAt.value?.timeIntervalSince1970 ?? 0, latestDeparture.addingTimeInterval(-270).timeIntervalSince1970, accuracy: 0.1)
    }
}
