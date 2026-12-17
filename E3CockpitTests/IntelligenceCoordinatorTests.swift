import SwiftData
import XCTest
@testable import E3Cockpit

final class IntelligenceCoordinatorTests: XCTestCase {
    func testTriggerGateRejectsShortRidesAndOutlierGateProtectsBaselines() async throws {
        try await MainActor.run {
            let container = try ModelContainer(
                for: IntelligenceProfile.self, SegmentStat.self, ParkingSpot.self,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            )
            let coordinator = IntelligenceCoordinator(modelContext: container.mainContext)
            let start = Date()

            // Too short (0.2 mi, 60 s) -> skipped
            let shortRide = TripRecord(
                rideStartedAt: start,
                predicted: .unavailable(reason: "none"),
                actual: TripMetrics(
                    arrival: .measured(start.addingTimeInterval(60), at: start.addingTimeInterval(60)),
                    energyWh: .measured(3.0, at: start.addingTimeInterval(60)),
                    arrivalSoCPercent: .unavailable(reason: "none")
                ),
                rideMode: .measured(.drive, at: start)
            )
            shortRide.distanceMiles = .measured(0.2, at: start.addingTimeInterval(60))
            let skipped = coordinator.processCompletedRide(shortRide)
            if case .skipped = skipped.eligibility {} else { XCTFail("Expected short ride to be skipped") }

            // 5 consistent 1.0 mi, 16 Wh rides -> baseline learns 16 Wh/mi
            for i in 0..<5 {
                let t0 = start.addingTimeInterval(Double(i) * 3_600)
                let ride = TripRecord(
                    rideStartedAt: t0,
                    predicted: TripMetrics(
                        arrival: .estimated(t0.addingTimeInterval(240), confidence: 0.5, sampleCount: i),
                        energyWh: .estimated(15.0, confidence: 0.5, sampleCount: i),
                        arrivalSoCPercent: .unavailable(reason: "none")
                    ),
                    actual: TripMetrics(
                        arrival: .measured(t0.addingTimeInterval(240), at: t0.addingTimeInterval(240)),
                        energyWh: .measured(16.0, at: t0.addingTimeInterval(240)),
                        arrivalSoCPercent: .unavailable(reason: "none")
                    ),
                    hashedSegmentIDs: ["seg_a"],
                    rideMode: .measured(.drive, at: t0)
                )
                ride.distanceMiles = .measured(1.0, at: t0.addingTimeInterval(240))
                let report = coordinator.processCompletedRide(ride)
                XCTAssertEqual(report.eligibility, .eligible)
                XCTAssertTrue(report.rejectedOutliers.isEmpty)
            }

            // Storm/heavy-cargo outlier: 40 Wh/mi -> rejected by 2.5-sigma gate, but counted in recentComparisons
            let tOutlier = start.addingTimeInterval(20_000)
            let outlier = TripRecord(
                rideStartedAt: tOutlier,
                predicted: TripMetrics(
                    arrival: .estimated(tOutlier.addingTimeInterval(240), confidence: 0.5, sampleCount: 5),
                    energyWh: .estimated(16.0, confidence: 0.5, sampleCount: 5),
                    arrivalSoCPercent: .unavailable(reason: "none")
                ),
                actual: TripMetrics(
                    arrival: .measured(tOutlier.addingTimeInterval(600), at: tOutlier.addingTimeInterval(600)),
                    energyWh: .measured(40.0, at: tOutlier.addingTimeInterval(600)),
                    arrivalSoCPercent: .unavailable(reason: "none")
                ),
                hashedSegmentIDs: ["seg_a"],
                rideMode: .measured(.drive, at: tOutlier)
            )
            outlier.distanceMiles = .measured(1.0, at: tOutlier.addingTimeInterval(600))
            let outlierReport = coordinator.processCompletedRide(outlier)
            XCTAssertTrue(outlierReport.rejectedOutliers.contains("energyBaseline.drive"))
            XCTAssertEqual(coordinator.profile.energyBaselines[.drive].value ?? 0, 16.0, accuracy: 0.001)
            XCTAssertEqual(coordinator.recentComparisons.count, 6)

            // Granular reset + full reset
            coordinator.reset(.energyBaseline(.drive))
            XCTAssertEqual(coordinator.profile.energyBaselines[.drive].value ?? 0, 15.0, accuracy: 0.001)
            coordinator.reset(.all)
            XCTAssertTrue(coordinator.recentComparisons.isEmpty)
            XCTAssertTrue(coordinator.snapshot(at: start).segmentIndex.isEmpty)
        }
    }
}
