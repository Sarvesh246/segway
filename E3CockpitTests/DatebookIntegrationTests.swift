import SwiftData
import XCTest
@testable import E3Cockpit

private final class IntegrationKeychain: KeychainBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Data] = [:]
    func read(service: String, account: String) throws -> Data? { lock.withLock { values["\(service):\(account)"] } }
    func write(_ data: Data, service: String, account: String) throws { lock.withLock { values["\(service):\(account)"] = data } }
    func delete(service: String, account: String) throws { lock.withLock { _ = values.removeValue(forKey: "\(service):\(account)") } }
}

private final class IntegrationTransport: DatebookHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    var requests: [URLRequest] = []
    var payload = Data()
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        lock.withLock { requests.append(request) }
        let res = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (payload, res)
    }
}

private final class IntegrationNotifier: LocalNotificationScheduling, @unchecked Sendable {
    private let lock = NSLock()
    var scheduled: [(id: String, at: Date)] = []
    var cancelled: [String] = []
    func scheduleGettingReady(id: String, title: String, body: String, at date: Date) async {
        lock.withLock { scheduled.append((id, date)) }
    }
    func cancel(ids: [String]) async { lock.withLock { cancelled.append(contentsOf: ids) } }
}

final class DatebookIntegrationTests: XCTestCase {
    private let tz = TimeZone(identifier: "America/Chicago")!
    private let origin = GeoCoordinate(latitude: 30.6152, longitude: -96.3429)
    private let zachry = GeoCoordinate(latitude: 30.6213, longitude: -96.3404)
    private let blocker = GeoCoordinate(latitude: 30.6194, longitude: -96.3426)
    private let westCampus = GeoCoordinate(latitude: 30.6025, longitude: -96.3575)
    private let grocery = GeoCoordinate(latitude: 30.6250, longitude: -96.3360)

    @MainActor
    func testVenueBindingAcrossDSTAndWriteBackGate() async throws {
        let container = try ModelContainer(for: VenueBinding.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let keychain = IntegrationKeychain()
        let store = KeychainCredentialStore(backend: keychain)
        try store.setString("tamu-oauth-token", for: .datebookToken)
        let transport = IntegrationTransport()
        let client = DatebookAPIClient(baseURL: URL(string: "https://datebook.tamu.edu")!, credentials: store, transport: transport)
        let service = DatebookSyncService(client: client, modelContext: container.mainContext)

        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        // Pre-DST (CDT, Oct 29) and Post-DST (CST, Nov 5)
        let oct29 = cal.date(from: DateComponents(year: 2026, month: 10, day: 29, hour: 10, minute: 0))!
        let nov05 = cal.date(from: DateComponents(year: 2026, month: 11, day: 5, hour: 10, minute: 0))!
        let nov12 = cal.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 10, minute: 0))!

        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let page1 = DatebookDeltaPage(series: [DatebookSeries(id: "eng-216", title: "ENG 216 Lab", occurrences: [
            DatebookEvent(id: "lab-oct29", title: "ENG 216 Lab", start: .measured(oct29, at: oct29), end: .measured(oct29.addingTimeInterval(3_000), at: oct29), room: "ENG 216 Lab"),
            DatebookEvent(id: "lab-nov05", title: "ENG 216 Lab", start: .measured(nov05, at: oct29), end: .measured(nov05.addingTimeInterval(3_000), at: oct29), room: "ENG 216 Lab")
        ])], nextSyncToken: "dst-1")
        transport.payload = try encoder.encode(page1)

        let r1 = try await service.syncForeground(now: oct29)
        XCTAssertEqual(r1.pendingVenuePrompts.count, 1)
        _ = try service.saveVenueBinding(for: r1.pendingVenuePrompts[0], coordinate: zachry, preferredRackID: "tamu/zach-north")

        let page2 = DatebookDeltaPage(events: [
            DatebookEvent(id: "lab-nov12", title: "ENG 216 Lab", start: .measured(nov12, at: oct29), end: .measured(nov12.addingTimeInterval(3_000), at: oct29), room: " eng  216 lab ")
        ], nextSyncToken: "dst-2")
        transport.payload = try encoder.encode(page2)
        let r2 = try await service.syncForeground(now: nov05)
        XCTAssertTrue(r2.pendingVenuePrompts.isEmpty)
        let resolvedNov12 = try XCTUnwrap(r2.resolvedEvents.first { $0.id == "lab-nov12" })
        XCTAssertFalse(resolvedNov12.needsVenueBinding)
        XCTAssertEqual(resolvedNov12.coordinate, zachry)
        XCTAssertEqual(resolvedNov12.preferredRackID, "tamu/zach-north")

        // Write-back blocked when isWriteBackEnabled == false (no POST sent)
        let countBefore = transport.requests.count
        do {
            try await client.writeLeaveByReminder(SmartLeaveByReminder(eventID: "lab-nov12", leaveBy: nov12, message: "Leave"))
            XCTFail("Expected writeBackDisabled")
        } catch let err as DatebookAPIError {
            XCTAssertEqual(err, .writeBackDisabled)
        }
        XCTAssertEqual(transport.requests.count, countBefore)
    }

    @MainActor
    func testTonightChargingAlertAndNotificationRecalculation() async throws {
        let notifier = IntegrationNotifier()
        let builder = DatebookItineraryBuilder(notificationScheduler: notifier, timeZone: tz)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let today = cal.date(from: DateComponents(year: 2026, month: 10, day: 15, hour: 8, minute: 0))!
        let tomorrow = cal.date(from: DateComponents(year: 2026, month: 10, day: 16, hour: 8, minute: 0))!

        let c1 = ResolvedDatebookEvent(event: DatebookEvent(id: "c1", title: "CSCE 315", start: .measured(tomorrow.addingTimeInterval(3_600), at: today), end: .measured(tomorrow.addingTimeInterval(6_600), at: today)), coordinate: zachry, preferredRackID: nil, needsVenueBinding: false)
        let c2 = ResolvedDatebookEvent(event: DatebookEvent(id: "c2", title: "MATH 308", start: .measured(tomorrow.addingTimeInterval(9_000), at: today), end: .measured(tomorrow.addingTimeInterval(12_000), at: today)), coordinate: blocker, preferredRackID: nil, needsVenueBinding: false)
        let c3 = ResolvedDatebookEvent(event: DatebookEvent(id: "c3", title: "ENGR 216", start: .measured(tomorrow.addingTimeInterval(14_400), at: today), end: .measured(tomorrow.addingTimeInterval(17_400), at: today)), coordinate: westCampus, preferredRackID: nil, needsVenueBinding: false)

        let learning = LearningSnapshot(
            capturedAt: today, baselines: EnergyBaselines(),
            usableCapacityWh: .estimated(340, confidence: 0.8, sampleCount: 10),
            adaptiveReservePercent: .estimated(15, confidence: 0.8, sampleCount: 10),
            prepOverhead: .estimated(300, confidence: 0.8, sampleCount: 5),
            exitOverhead: .estimated(60, confidence: 0.8, sampleCount: 5),
            tradeOffWeights: TripTradeOffWeights(), seasonalBins: [], segmentIndex: [:],
            modeSpeeds: [:], etaBiasSeconds: PersonalETAModel.priorBias()
        )

        let res1 = try await builder.buildDailyItinerary(
            for: tomorrow, events: [c1, c2, c3], origin: .measured(origin, at: today),
            chargePercent: .measured(17.0, at: today), learning: learning,
            reservePercent: .estimated(15, confidence: 0.8, sampleCount: 10),
            tomorrowEvents: [c1, c2, c3], now: today
        )
        XCTAssertGreaterThan(res1.cumulativeDailyWh.value ?? 0, 10.0)
        XCTAssertNotNil(res1.tonightChargingPrompt?.value)
        XCTAssertEqual(notifier.scheduled.count, 1)
        let firstReady = try XCTUnwrap(notifier.scheduled.first?.at)

        // Edit first class 30 min earlier -> cancels old notification and reschedules earlier
        let c1Edited = ResolvedDatebookEvent(event: DatebookEvent(id: "c1", title: "CSCE 315", start: .measured(tomorrow.addingTimeInterval(1_800), at: today), end: .measured(tomorrow.addingTimeInterval(4_800), at: today)), coordinate: zachry, preferredRackID: nil, needsVenueBinding: false)
        _ = try await builder.buildDailyItinerary(
            for: tomorrow, events: [c1Edited, c2, c3], origin: .measured(origin, at: today),
            chargePercent: .measured(17.0, at: today), learning: learning,
            reservePercent: .estimated(15, confidence: 0.8, sampleCount: 10),
            tomorrowEvents: [c1Edited, c2, c3], now: today
        )
        XCTAssertEqual(notifier.cancelled.count, 1)
        XCTAssertEqual(notifier.scheduled.count, 2)
        XCTAssertEqual(firstReady.timeIntervalSince(notifier.scheduled[1].at), 1_800, accuracy: 5)
    }

    func testCrossDayErrandOptimizerPrefersThursdayWhenSavingOver40PercentWh() async throws {
        let optimizer = CrossDayErrandOptimizer(timeZone: tz)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let now = cal.date(from: DateComponents(year: 2026, month: 10, day: 18, hour: 12, minute: 0))!
        let mon = cal.date(from: DateComponents(year: 2026, month: 10, day: 19, hour: 9, minute: 0))!
        let thu = cal.date(from: DateComponents(year: 2026, month: 10, day: 22, hour: 9, minute: 0))!

        let monEvent = ResolvedDatebookEvent(event: DatebookEvent(id: "mon-1", title: "West Campus Rush", start: .measured(mon, at: now), end: .measured(mon.addingTimeInterval(3_600), at: now)), coordinate: westCampus, preferredRackID: nil, needsVenueBinding: false)
        let thuEvent = ResolvedDatebookEvent(event: DatebookEvent(id: "thu-1", title: "ENG 216 Lab", start: .measured(thu, at: now), end: .measured(thu.addingTimeInterval(3_600), at: now)), coordinate: zachry, preferredRackID: nil, needsVenueBinding: false)
        let task = ErrandCandidate(task: DatebookTask(id: "heb-1", title: "Groceries", dueAt: .measured(thu.addingTimeInterval(43_200), at: now)), coordinate: grocery)

        let learning = LearningSnapshot(
            capturedAt: now, baselines: EnergyBaselines(),
            usableCapacityWh: .estimated(340, confidence: 0.8, sampleCount: 10),
            adaptiveReservePercent: .estimated(10, confidence: 0.5, sampleCount: 5),
            prepOverhead: .estimated(120, confidence: 0.5, sampleCount: 5),
            exitOverhead: .estimated(60, confidence: 0.5, sampleCount: 5),
            tradeOffWeights: TripTradeOffWeights(), seasonalBins: [], segmentIndex: [:],
            modeSpeeds: [:], etaBiasSeconds: PersonalETAModel.priorBias()
        )

        let monOnly = await optimizer.optimize(tasks: [task], dailySchedules: [(mon, [monEvent])], origin: .measured(origin, at: now), chargePercent: .measured(90, at: now), learning: learning, now: now)
        let thuOnly = await optimizer.optimize(tasks: [task], dailySchedules: [(thu, [thuEvent])], origin: .measured(origin, at: now), chargePercent: .measured(90, at: now), learning: learning, now: now)
        let combined = await optimizer.optimize(tasks: [task], dailySchedules: [(mon, [monEvent]), (thu, [thuEvent])], origin: .measured(origin, at: now), chargePercent: .measured(90, at: now), learning: learning, now: now)

        let monWh = try XCTUnwrap(monOnly.first?.extraWh.value)
        let thuWh = try XCTUnwrap(thuOnly.first?.extraWh.value)
        XCTAssertLessThan(thuWh, monWh * 0.60)
        XCTAssertEqual(combined.first?.anchorLabel, "ENG 216 Lab")
    }
}
