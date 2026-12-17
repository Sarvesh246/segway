import XCTest
@testable import E3Cockpit

private final class MockNotificationScheduler: LocalNotificationScheduling, @unchecked Sendable {
    private let lock = NSLock()
    var scheduled: [(id: String, title: String, at: Date)] = []
    var cancelled: [String] = []

    func scheduleGettingReady(id: String, title: String, body: String, at date: Date) async {
        lock.withLock { scheduled.append((id, title, date)) }
    }

    func cancel(ids: [String]) async {
        lock.withLock { cancelled.append(contentsOf: ids) }
    }
}

final class DatebookItineraryBuilderTests: XCTestCase {
    @MainActor
    func testBuildsVerifiedPlanSchedulesNotificationAndSurfacesTonightPrompt() async throws {
        let scheduler = MockNotificationScheduler()
        let tz = TimeZone(identifier: "America/Chicago")!
        let builder = DatebookItineraryBuilder(notificationScheduler: scheduler, timeZone: tz)

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let classStart = now.addingTimeInterval(3_600)
        let originCoord = GeoCoordinate(latitude: 30.615, longitude: -96.342)
        let classCoord = GeoCoordinate(latitude: 30.621, longitude: -96.338)

        let event = DatebookEvent(
            id: "ev-1", title: "CSCE 315",
            start: .measured(classStart, at: now),
            end: .measured(classStart.addingTimeInterval(3_000), at: now)
        )
        let resolved = ResolvedDatebookEvent(
            event: event, coordinate: classCoord, preferredRackID: "tamu/1", needsVenueBinding: false
        )

        let learning = LearningSnapshot(
            capturedAt: now,
            baselines: EnergyBaselines(),
            usableCapacityWh: .estimated(340, confidence: 0.8, sampleCount: 10),
            adaptiveReservePercent: .estimated(10, confidence: 0.5, sampleCount: 5),
            prepOverhead: .estimated(300, confidence: 0.8, sampleCount: 5),
            exitOverhead: .estimated(60, confidence: 0.8, sampleCount: 5),
            tradeOffWeights: TripTradeOffWeights(),
            seasonalBins: [],
            segmentIndex: [:],
            modeSpeeds: [:],
            etaBiasSeconds: PersonalETAModel.priorBias()
        )

        // Low SoC (12%) with no overnight charging window triggers tonight-for-tomorrow prompt
        let result = try await builder.buildDailyItinerary(
            for: now,
            events: [resolved],
            origin: .measured(originCoord, at: now),
            chargePercent: .measured(12.0, at: now),
            learning: learning,
            chargingWindows: [],
            tomorrowEvents: [resolved],
            now: now
        )

        XCTAssertNotNil(result.itineraryCard)
        XCTAssertGreaterThan(result.cumulativeDailyWh.value ?? 0, 0)
        XCTAssertNotNil(result.departureAlert?.startGettingReadyAt.value)
        XCTAssertEqual(scheduler.scheduled.count, 1)
        XCTAssertNotNil(result.tonightChargingPrompt?.value)
    }
}
