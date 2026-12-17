import XCTest
@testable import E3Cockpit

final class IntelligenceSnapshotAdapterTests: XCTestCase {
    func testAdapterFeedsEnergyPredictorAndMultiStopPlanner() {
        let now = Date()
        var baselines = EnergyBaselines()
        baselines[.drive] = .estimated(17.5, confidence: 0.8, sampleCount: 20)
        let snapshot = LearningSnapshot(
            capturedAt: now,
            baselines: baselines,
            usableCapacityWh: .estimated(325.0, confidence: 0.75, sampleCount: 30),
            adaptiveReservePercent: .estimated(14.0, confidence: 0.7, sampleCount: 12),
            prepOverhead: .estimated(120, confidence: 0.6, sampleCount: 8),
            exitOverhead: .estimated(60, confidence: 0.6, sampleCount: 8),
            tradeOffWeights: TripTradeOffWeights(),
            seasonalBins: [],
            segmentIndex: [:],
            modeSpeeds: [:],
            etaBiasSeconds: PersonalETAModel.priorBias()
        )
        let adapter = IntelligenceSnapshotAdapter(snapshot: snapshot)
        XCTAssertEqual(adapter.usableCapacityWh(at: now).value ?? 0, 325.0, accuracy: 0.001)
        XCTAssertEqual(adapter.visitPrepOverhead().value ?? 0, 120.0, accuracy: 0.001)

        let inputs = adapter.energyInputs(
            mode: .measured(.drive, at: now),
            recovery: .measured(.medium, at: now),
            massKg: .measured(85, at: now),
            chargePercent: .measured(90, at: now),
            fallbackReservePercent: .estimated(10, confidence: 0, sampleCount: 0)
        )
        XCTAssertEqual(inputs.usableWh.value ?? 0, 325.0, accuracy: 0.001)
        XCTAssertEqual(inputs.reservePercent.value ?? 0, 14.0, accuracy: 0.001)
        XCTAssertEqual(inputs.rates[.drive].value ?? 0, 17.5, accuracy: 0.001)
    }
}
