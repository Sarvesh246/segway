import SwiftData
import XCTest
@testable import E3Cockpit

final class SegmentStatTests: XCTestCase {
    func testCompoundIdentityKeepsOtherBucketsSeparate() async throws {
        try await MainActor.run {
            let container = try ModelContainer(
                for: SegmentStat.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            )
            let writer = ModelContext(container)
            writer.insert(SegmentStat(segmentHash: "hash", weekday: .monday, timeOfDay: .morning))
            writer.insert(SegmentStat(segmentHash: "hash", weekday: .monday, timeOfDay: .evening))
            writer.insert(SegmentStat(segmentHash: "hash", weekday: .tuesday, timeOfDay: .morning))
            try writer.save()

            let updater = ModelContext(container)
            updater.insert(SegmentStat(segmentHash: "hash", weekday: .monday, timeOfDay: .morning, sampleCount: 1))
            try updater.save()

            let saved = try ModelContext(container).fetch(FetchDescriptor<SegmentStat>())
            XCTAssertEqual(saved.count, 3)
            XCTAssertEqual(saved.first { $0.weekday == .monday && $0.timeOfDay == .morning }?.sampleCount, 1)
        }
    }
}
