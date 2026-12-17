import XCTest
@testable import E3Cockpit

final class DecisionAndReserveModelTests: XCTestCase {
    func testTradeOffWeightsShiftTowardAcceptedChoice() {
        let model = DecisionAndReserveModel()
        var weights = TripTradeOffWeights(travelTime: 0.25, energy: 0.25, walking: 0.25, preferredSegments: 0.25)
        let chosen = TripTradeOffWeights(travelTime: 0.1, energy: 0.6, walking: 0.15, preferredSegments: 0.15)
        let rejected = TripTradeOffWeights(travelTime: 0.6, energy: 0.1, walking: 0.15, preferredSegments: 0.15)

        model.updateTradeOffWeights(chosen: chosen, alternatives: [rejected], current: &weights)
        XCTAssertGreaterThan(weights.energy ?? 0, weights.travelTime ?? 1)
        let sum = (weights.travelTime ?? 0) + (weights.energy ?? 0) + (weights.walking ?? 0) + (weights.preferredSegments ?? 0)
        XCTAssertEqual(sum, 1.0, accuracy: 0.001)
    }

    func testAdaptiveReserveFormula() {
        let model = DecisionAndReserveModel()
        let params = AdaptiveReserveParameters(isEnabled: true, minimumSoCPercent: 12.0, maximumSoCPercent: 30.0, uncertaintyWeight: 1.5)
        let rmse: P3<Double> = .estimated(4.0, confidence: 0.8, sampleCount: 12)
        // max(12, 10 + 1.5 * 4 + 2.0 + 1.5) = 19.5
        let reserve = model.adaptiveReservePercent(
            params: params, socRMSEPercentPoints: rmse,
            unfamiliarDeltaPercent: 2.0, coldDeltaPercent: 1.5
        )
        XCTAssertEqual(reserve.value ?? 0, 19.5, accuracy: 0.001)
    }
}
