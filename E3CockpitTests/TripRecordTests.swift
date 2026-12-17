import Foundation
import SwiftData
import XCTest
@testable import E3Cockpit

final class TripRecordTests: XCTestCase {
    func testSwiftDataRoundTripKeepsPredictedAndObservedMetrics() async throws {
        try await MainActor.run {
            let container = try ModelContainer(
                for: TripRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            )
            let date = Date(timeIntervalSince1970: 100)
            let predicted = TripMetrics(
                arrival: .estimated(date, confidence: 0.7, sampleCount: 5),
                energyWh: .estimated(16, confidence: 0.6, sampleCount: 5),
                arrivalSoCPercent: .estimated(80, confidence: 0.6, sampleCount: 5)
            )
            let actual = TripMetrics(
                arrival: .measured(date.addingTimeInterval(30), at: date.addingTimeInterval(30)),
                energyWh: .unavailable(reason: "Power recording interrupted"),
                arrivalSoCPercent: .stale(82, lastMeasured: date)
            )
            let trip = TripRecord(
                rideStartedAt: date.addingTimeInterval(-600), predicted: predicted, actual: actual,
                hashedSegmentIDs: ["hash-a", "hash-b", "hash-a"], parkingSpotID: "tamu/6750",
                visitedPlaceIDs: ["lab"]
            )
            container.mainContext.insert(trip)
            try container.mainContext.save()

            let saved = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<TripRecord>()).first)
            XCTAssertEqual(saved.predicted, predicted)
            XCTAssertEqual(saved.actual, actual)
            XCTAssertEqual(saved.hashedSegmentIDs, ["hash-a", "hash-b", "hash-a"])
            XCTAssertEqual(saved.parkingSpotID, "tamu/6750")
            XCTAssertEqual(saved.visitedPlaceIDs, ["lab"])
        }
    }
}
