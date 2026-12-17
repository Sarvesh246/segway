import XCTest
@testable import E3Cockpit

final class PersonalETAModelTests: XCTestCase {
    func testShrinkageBlendAndDismountCap() {
        let model = PersonalETAModel()
        let modeBaseline: P3<Double> = .estimated(15.0, confidence: 0.5, sampleCount: 5)
        let segmentSpeed: P3<Double> = .estimated(9.0, confidence: 0.5, sampleCount: 5)

        // w_s = 5 / (5 + 5) = 0.5 -> 0.5 * 9 + 0.5 * 15 = 12.0 mph
        let effective = model.effectiveSpeedMPH(mode: .drive, modeBaselineMPH: modeBaseline, segmentSpeedMPH: segmentSpeed)
        XCTAssertEqual(effective.value ?? 0, 12.0, accuracy: 0.001)

        let dismount = model.effectiveSpeedMPH(
            mode: .drive, modeBaselineMPH: modeBaseline, segmentSpeedMPH: segmentSpeed, requiresDismount: true
        )
        XCTAssertEqual(dismount.value ?? 99, 3.0, accuracy: 0.001)
    }

    func testOutlierGateAccelerationAndBiasCorrection() {
        let model = PersonalETAModel()
        var speed = PersonalETAModel.priorModeSpeed(for: .drive)
        var variance = 0.0
        for _ in 0..<5 {
            XCTAssertTrue(model.updateModeSpeed(observedMPH: 15.0, mode: .drive, current: &speed, variance: &variance))
        }
        // Extreme storm/slowdown outlier > 2.5 sigma rejected
        XCTAssertFalse(model.updateModeSpeed(observedMPH: 4.0, mode: .drive, current: &speed, variance: &variance))
        XCTAssertEqual(speed.value ?? 0, 15.0, accuracy: 0.001)

        let penalty = model.accelerationPenaltySeconds(cruisingSpeedMPH: 15.0, mode: .drive, segmentMiles: 0.5)
        XCTAssertGreaterThan(penalty, 0)

        var bias = PersonalETAModel.priorBias()
        var biasVar = 0.0
        for _ in 0..<5 {
            XCTAssertTrue(model.updateSystematicBias(predictedSeconds: 300, actualSeconds: 360, current: &bias, variance: &biasVar))
        }
        let corrected = model.applyBiasCorrection(rawSeconds: 300, bias: bias)
        XCTAssertEqual(corrected.value ?? 0, 330.0, accuracy: 0.01)
    }
}
