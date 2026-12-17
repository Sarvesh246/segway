import XCTest
@testable import E3Cockpit

final class ModelAccuracyTrackerTests: XCTestCase {
    func testRollingWindowMAERMSEBiasAndWeakPredictionFlags() {
        let tracker = ModelAccuracyTracker()
        let start = Date()
        var records: [TripRecord] = []

        // Create 35 rides; oldest 5 have huge errors (100 min), latest 30 have steady +2 min / -4 pp / +1 Wh/mi
        for i in 0..<35 {
            let t0 = start.addingTimeInterval(Double(i) * 3_600)
            let isOld = i < 5
            let etaErrSec: Double = isOld ? 6_000 : 120
            let socErr: Double = isOld ? -30 : -4
            let energyErr: Double = isOld ? 25 : 1
            let confidence: Double = (i == 34) ? 0.3 : 0.8 // 1 weak prediction in recent 30
            let r = TripRecord(
                rideStartedAt: t0,
                predicted: TripMetrics(
                    arrival: .estimated(t0.addingTimeInterval(300), confidence: confidence, sampleCount: i),
                    energyWh: .estimated(15.0, confidence: confidence, sampleCount: i),
                    arrivalSoCPercent: .estimated(80.0, confidence: confidence, sampleCount: i)
                ),
                actual: TripMetrics(
                    arrival: .measured(t0.addingTimeInterval(300 + etaErrSec), at: t0),
                    energyWh: .measured(15.0 + energyErr, at: t0),
                    arrivalSoCPercent: .measured(80.0 + socErr, at: t0)
                )
            )
            r.distanceMiles = .measured(1.0, at: t0)
            records.append(r)
        }

        let summary = tracker.summarize(records)
        XCTAssertEqual(summary.etaMinutes.value?.sampleCount, 30)
        XCTAssertEqual(summary.etaMinutes.value?.mae ?? 0, 2.0, accuracy: 0.01)
        XCTAssertEqual(summary.etaMinutes.value?.rmse ?? 0, 2.0, accuracy: 0.01)
        XCTAssertEqual(summary.etaMinutes.value?.bias ?? 0, 2.0, accuracy: 0.01)
        XCTAssertEqual(summary.arrivalSoCPP.value?.bias ?? 0, -4.0, accuracy: 0.01)
        XCTAssertEqual(summary.energyWhPerMile.value?.mae ?? 0, 1.0, accuracy: 0.01)
        XCTAssertTrue(summary.hasWeakPredictions)

        let flags = tracker.weakPredictionFlags(in: records)
        XCTAssertEqual(flags[.arrival], 1)
    }
}
