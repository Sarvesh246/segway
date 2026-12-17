import SwiftData
import XCTest
@testable import E3Cockpit

final class IntelligenceProfileTests: XCTestCase {
    func testGranularEditsAndResetsPersist() async throws {
        try await MainActor.run {
            let container = try ModelContainer(
                for: IntelligenceProfile.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            )
            let profile = IntelligenceProfile()
            XCTAssertEqual(profile.energyBaselines[.eco].value, 11)
            XCTAssertEqual(profile.energyBaselines[.drive].value, 15)
            XCTAssertEqual(profile.energyBaselines[.sport].value, 21)

            let learned: ProvenancedValue<Double> = .estimated(13, confidence: 0.9, sampleCount: 24)
            profile.energyBaselines[.eco] = learned
            profile.energyBaselines[.sport] = learned
            profile.resetBaseline(for: .sport)
            var window = ChargingWindow(
                weekdays: [.monday], timeZoneID: "America/Chicago",
                startMinuteOfDay: 1_320, endMinuteOfDay: 360
            )
            let removed = ChargingWindow(
                weekdays: [.friday], timeZoneID: "America/Chicago",
                startMinuteOfDay: 1_320, endMinuteOfDay: 360
            )
            profile.upsert(window, in: \.chargingWindows)
            profile.upsert(removed, in: \.chargingWindows)
            window.targetSoCPercent = 90
            profile.upsert(window, in: \.chargingWindows)
            profile.remove(id: removed.id, from: \.chargingWindows)
            container.mainContext.insert(profile)
            try container.mainContext.save()

            let saved = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<IntelligenceProfile>()).first)
            XCTAssertEqual(saved.energyBaselines[.eco], learned)
            XCTAssertEqual(saved.energyBaselines[.sport], .estimated(21, confidence: 0, sampleCount: 0))
            XCTAssertEqual(saved.chargingWindows, [window])
        }
    }
}
