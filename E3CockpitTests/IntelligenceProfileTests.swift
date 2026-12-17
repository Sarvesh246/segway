import SwiftData
import XCTest
@testable import E3Cockpit

final class IntelligenceProfileTests: XCTestCase {
    @MainActor
    func testEmptyPreferenceGroupsSurviveSaveAndReset() throws {
        let store = try ModelContainer(for: IntelligenceProfile.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = store.mainContext
        let profile = IntelligenceProfile()
        context.insert(profile)
        try context.save()
        profile.adaptiveReserve = AdaptiveReserveParameters(isEnabled: false)
        profile.tradeOffWeights = TripTradeOffWeights(energy: 0.75)
        try context.save()
        let other = ModelContext(store)
        let saved = try XCTUnwrap(other.fetch(FetchDescriptor<IntelligenceProfile>()).first)
        XCTAssertEqual(saved.resolvedReserve.isEnabled, false)
        XCTAssertEqual(saved.resolvedWeights.energy, 0.75)
        profile.adaptiveReserve = nil
        profile.tradeOffWeights = nil
        try context.save()
        let fresh = ModelContext(store)
        let reset = try XCTUnwrap(fresh.fetch(FetchDescriptor<IntelligenceProfile>()).first)
        XCTAssertEqual(reset.resolvedReserve, AdaptiveReserveParameters())
        XCTAssertEqual(reset.resolvedWeights, TripTradeOffWeights())
    }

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
