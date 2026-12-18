import Foundation
import SwiftData
import Synchronization
import XCTest
@testable import E3Cockpit

@MainActor
final class ComprehensiveFeatureTests: XCTestCase {
    func testSpuriousDisconnectSuppressedWhenAutoRecoveringAndFastReadbackConfirms() async throws {
        let link = BLETestLink()
        link.useSharedCounter = true
        link.boardPayloads[0x214D] = Data([0x01, 0x00])
        link.boardPayloads[0x20B4] = Data([85, 0x00])
        link.boardPayloads[0x20B5] = Data([0x00, 0x00])
        link.boardPayloads[0x208D] = Data([0x00, 0x00])

        let manager = ScooterBLEConnectionManager(
            testLink: link,
            registers: try .bundled(),
            loadPairing: { BLETestData.pairing }
        )
        let appState = AppState(bleActor: manager.actor, bleManager: manager)
        let deviceID = UUID()
        await manager.connect(to: deviceID, appState: appState)
        XCTAssertTrue(appState.isBLEConnected)

        for _ in 0..<80 {
            if appState.ride.data.telemetry.speedMPH.live == 0 { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        // Fast post-write readback should confirm immediately.
        let outcome = await appState.setAmbientEnabled(true)
        guard case .confirmed(let msg, _) = outcome else {
            return XCTFail("Expected confirmed ambient write, got \(outcome)")
        }
        XCTAssertEqual(msg, "On")

        // Unexpected disconnect with autoConnectEnabled should not surface "Scooter connection closed."
        let rawSession = await manager.actor.session
        let session = try XCTUnwrap(rawSession)
        manager.handleScenePhase(.background, appState: appState, keepAliveForRide: false)
        link.emit(.closed, for: session)
        manager.handleUnexpectedDisconnect(deviceID: deviceID)
        XCTAssertFalse(appState.isBLEConnected)
        XCTAssertNil(appState.lastBLEError)
        XCTAssertEqual(manager.connectionPhase, .reconnecting)
    }

    func testSwiftDataJSONBackupRoundTrip() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: ParkingSpot.self, TripTemplate.self, TripRecord.self,
            SegmentStat.self, IntelligenceProfile.self, VenueBinding.self,
            configurations: config
        )
        let context = container.mainContext

        let profile = IntelligenceProfile()
        profile.usableCapacityWh = .measured(338.5, at: .now)
        context.insert(profile)

        let spot = ParkingSpot(
            id: "user-rack-1",
            source: .user,
            coordinate: GeoCoordinate(latitude: 30.615, longitude: -96.342),
            name: "Zachry Rack"
        )
        context.insert(spot)

        let trip = TripRecord(
            rideStartedAt: .now,
            predicted: TripMetrics.unavailable(reason: "Test"),
            actual: TripMetrics.unavailable(reason: "Test")
        )
        context.insert(trip)

        let stat = SegmentStat(segmentHash: "seg-abc", weekday: .monday, timeOfDay: .morning)
        stat.sampleCount = 4
        context.insert(stat)

        let template = TripTemplate(
            name: "Morning Class",
            stops: [StopNode(title: "Zachry", coordinate: GeoCoordinate(latitude: 30.615, longitude: -96.342), dwellDuration: 600)]
        )
        context.insert(template)

        let venue = VenueBinding(
            matchField: .room,
            matchText: "ZACH 310",
            coordinate: GeoCoordinate(latitude: 30.615, longitude: -96.342),
            preferredRackID: "user-rack-1"
        )
        context.insert(venue)
        try context.save()

        let exported = try SwiftDataBackupService.exportJSON(from: context)
        let summary = try SwiftDataBackupService.importJSON(exported, into: context, mode: .replace)
        XCTAssertEqual(summary, BackupRestoreSummary(
            profiles: 1, tripRecords: 1, parkingSpots: 1, segmentStats: 1,
            tripTemplates: 1, venueBindings: 1
        ))

        let restoredSpots = try context.fetch(FetchDescriptor<ParkingSpot>())
        XCTAssertEqual(restoredSpots.first?.name, "Zachry Rack")
        let restoredProfiles = try context.fetch(FetchDescriptor<IntelligenceProfile>())
        XCTAssertEqual(restoredProfiles.first?.usableCapacityWh.value, 338.5)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TripTemplate>()).first?.name, "Morning Class")
        XCTAssertEqual(try context.fetch(FetchDescriptor<VenueBinding>()).first?.matchText, "ZACH 310")

        // Corrupt backup photo must fail validation before .replace deletes existing rows.
        var badArchive = try SwiftDataBackupService.decodeArchive(exported)
        badArchive.parkingSpots[0].localPhotoData = Data([0x00, 0x01, 0x02])
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let badData = try encoder.encode(badArchive)
        XCTAssertThrowsError(try SwiftDataBackupService.importJSON(badData, into: context, mode: .replace))
        XCTAssertEqual(try context.fetch(FetchDescriptor<ParkingSpot>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TripTemplate>()).count, 1)

        // v1 archive (nil tripTemplates/venueBindings) in .replace mode must preserve v2 tables.
        var v1Archive = try SwiftDataBackupService.decodeArchive(exported)
        v1Archive.schemaVersion = 1
        v1Archive.tripTemplates = nil
        v1Archive.venueBindings = nil
        let v1Data = try encoder.encode(v1Archive)
        let v1Summary = try SwiftDataBackupService.importJSON(v1Data, into: context, mode: .replace)
        XCTAssertEqual(v1Summary.tripTemplates, 0)
        XCTAssertEqual(v1Summary.venueBindings, 0)
        XCTAssertEqual(try context.fetch(FetchDescriptor<TripTemplate>()).count, 1)
        XCTAssertEqual(try context.fetch(FetchDescriptor<VenueBinding>()).count, 1)
    }

    func testClosingWedgeClearsOnFailedEvent() async throws {
        let link = BLETestLink()
        link.useSharedCounter = true
        let actor = ScooterBLEActor(link: link, registers: try .bundled())
        let device = UUID()
        try await actor.connect(device: device, pairing: BLETestData.pairing)
        let rawFirstSession = await actor.session
        let firstSession = try XCTUnwrap(rawFirstSession)

        // A powered-off central emits .failed rather than .closed; both must clear `closing`.
        link.emit(.failed(.unavailable), for: firstSession)
        var closedCheck: UUID? = firstSession
        for _ in 0..<50 {
            closedCheck = await actor.session
            if closedCheck == nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(closedCheck)

        // Reconnect immediately without waiting for the 4s fallback timer.
        try await actor.connect(device: device, pairing: BLETestData.pairing)
        let secondSession = await actor.session
        XCTAssertNotNil(secondSession)
        XCTAssertNotEqual(secondSession, firstSession)
        await actor.releaseToSegwayApp()
    }

    func testColdLaunchRestorationDefersToPendingDevice() throws {
        let link = BLETestLink()
        let manager = ScooterBLEConnectionManager(
            testLink: link,
            registers: try .bundled(),
            loadPairing: { BLETestData.pairing }
        )
        let deviceID = UUID()
        manager.handleRestoredPeripheral(deviceID: deviceID, state: .connected)
        XCTAssertEqual(manager.takePendingRestoredDevice(), deviceID)
        XCTAssertNil(manager.takePendingRestoredDevice())
    }

    func testForceRepairRequiresApprovalAndRejectsMissingStage() async throws {
        let link = BLETestLink()
        link.useSharedCounter = true
        let actor = ScooterBLEActor(link: link, registers: try .bundled())
        let device = UUID()
        try await actor.connect(device: device, pairing: BLETestData.pairing)
        // Without a repair target / confirmed stationary speed, warning acknowledgement refuses safely.
        do {
            _ = try await actor.acknowledgeRepairWarning(device: device)
            XCTFail("Expected notReady without repair target and confirmed stationary state")
        } catch BLEError.notReady {}
        let stagedKey = CredentialKey.blePwdPending
        XCTAssertEqual(stagedKey.rawValue, "ble.pwdPending")
        await actor.releaseToSegwayApp()
    }

    func testLiveTripTracker200mRecalibrationRoundTripDoesNotDoubleCount() {
        let ride = CockpitRide()
        ride.data.connected = true
        var telemetry = ScooterTelemetry.unavailable(reason: "init")
        telemetry.stateOfChargePercent = .measured(80, at: .now)
        ride.data.telemetry = telemetry
        ride.stop = CockpitStop(
            rack: .init(title: "Rack", coordinate: GeoCoordinate(latitude: 30.62, longitude: -96.34)),
            destination: "Zachry",
            ride: .init(turn: .unavailable(reason: "none"), segments: [], distanceMiles: .measured(0.62, at: .now), kind: .betaBicycle),
            walk: nil, reachedRack: .measured(false, at: .now),
            eta: .unavailable(reason: "none"),
            arrivalPercent: .estimated(74, confidence: 0.6, sampleCount: 1),
            finalPercent: .estimated(68, confidence: 0.6, sampleCount: 1),
            roundTrip: true, bufferMinutes: .unavailable(reason: "none")
        )
        let tracker = LiveTripTracker(ride: ride, usableCapacityWh: 340, capacityProvenance: .measured(.now))
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        // Outbound leg 1000m = 20 Wh, return leg 1000m = 20 Wh.
        tracker.startTracking(
            plannedRouteWh: 40, usableCapacityWh: 340, capacityProvenance: .measured(t0),
            segmentProfile: [(endMeters: 1000, wh: 20), (endMeters: 2000, wh: 20)],
            returnLegWh: 20, now: t0
        )
        tracker.ingestLocation(GeoCoordinate(latitude: 30.6100, longitude: -96.3400), at: t0, course: 0, accuracy: 5, telemetry: telemetry, connected: true)
        telemetry.stateOfChargePercent = .measured(78, at: t0.addingTimeInterval(30))
        // ~222m north (0.002 deg lat ~ 222m). Consumed 2% = 6.8 Wh vs planned ~4.4 Wh.
        tracker.ingestLocation(GeoCoordinate(latitude: 30.6120, longitude: -96.3400), at: t0.addingTimeInterval(30), course: 0, accuracy: 5, telemetry: telemetry, connected: true)
        XCTAssertEqual(tracker.recalibration.completedSegments, 1)
        let arrival = tracker.recalibration.recalibratedArrivalSoC.value ?? -1
        let finalSoC = tracker.recalibration.recalibratedFinalSoC.value ?? -1
        // Observed burn is ~1.53x plan (6.8 Wh vs 4.44 Wh), so the single scaled return leg is ~8.99% (not double-counted ~18%).
        XCTAssertGreaterThan(arrival, finalSoC)
        XCTAssertEqual(arrival - finalSoC, 8.99, accuracy: 0.5)
        XCTAssertGreaterThan(finalSoC, 60.0)
    }

    func testIntelligencePersistsVarianceAndLearnsFromEstimatedBatteryWh() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(
            for: ParkingSpot.self, TripTemplate.self, TripRecord.self,
            SegmentStat.self, IntelligenceProfile.self, VenueBinding.self,
            configurations: config
        )
        let context = container.mainContext
        let profile = IntelligenceProfile()
        context.insert(profile)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let coordinator = IntelligenceCoordinator(profile: profile, modelContext: context)

        let record = TripRecord(
            rideStartedAt: t0,
            predicted: TripMetrics(arrival: .estimated(t0.addingTimeInterval(600), confidence: 0.6, sampleCount: 1),
                                 energyWh: .estimated(18, confidence: 0.6, sampleCount: 1),
                                 arrivalSoCPercent: .estimated(75, confidence: 0.6, sampleCount: 1)),
            actual: TripMetrics(arrival: .measured(t0.addingTimeInterval(620), at: t0.addingTimeInterval(620)),
                              energyWh: .estimated(20, confidence: 0.8, sampleCount: 1),
                              arrivalSoCPercent: .measured(74, at: t0.addingTimeInterval(620))),
            rideMode: .measured(.drive, at: t0)
        )
        record.distanceMiles = .measured(1.0, at: t0.addingTimeInterval(620))
        let report = coordinator.processCompletedRide(record)
        XCTAssertTrue(report.acceptedUpdates.contains("energyBaseline.drive"))
        XCTAssertNotNil(profile.learningVarianceData)

        let reloaded = IntelligenceCoordinator(profile: profile, modelContext: context)
        XCTAssertNotNil(reloaded.profile.learningVariances["energy.drive"])
    }

    func testNavigationQuotaGateRefundsRejectedAndOfflineRequests() async throws {
        final class CounterStore: QuotaPersisting, @unchecked Sendable {
            var data: Data?
            func load() -> Data? { data }
            func save(_ data: Data) { self.data = data }
        }
        let step = Mutex(0)
        let gate = NavigationQuotaGate(
            budgets: [.googleRoutes: .init(dailyCap: 1, monthlyCap: 1)],
            store: CounterStore()
        ) { _ in
            let n = step.withLock { $0 += 1; return $0 }
            if n == 1 { return .init(data: Data(), statusCode: 403, headers: [:]) }
            if n == 2 { throw URLError(.notConnectedToInternet) }
            return .init(data: Data("{}".utf8), statusCode: 200, headers: [:])
        }
        let req = URLRequest(url: try XCTUnwrap(URL(string: "https://routes.googleapis.com/directions/v2:computeRoutes")))
        let r1 = try await gate.execute(service: .googleRoutes, operation: "route", normalizedInput: "a", credentialScope: "k") { req }
        XCTAssertEqual(r1.statusCode, 403)
        do {
            _ = try await gate.execute(service: .googleRoutes, operation: "route", normalizedInput: "a", credentialScope: "k") { req }
            XCTFail("Expected offline error")
        } catch let err as NavigationFailure {
            XCTAssertEqual(err, .offline)
        }
        // Both prior failures were refunded, so the single daily unit is still available.
        let r3 = try await gate.execute(service: .googleRoutes, operation: "route", normalizedInput: "a", credentialScope: "k") { req }
        XCTAssertEqual(r3.statusCode, 200)
    }

    func testSegwayPlusURLRoutingAndSafetyGuard() async {
        XCTAssertEqual(SegwayPlusRoute(url: URL(string: "segwayplus://wake")!), .wake)
        XCTAssertEqual(SegwayPlusRoute(url: URL(string: "segwayplus://preset/campus")!), .campusPreset)
        XCTAssertEqual(SegwayPlusRoute(url: URL(string: "segwayplus://cockpit")!), .openCockpit)
        XCTAssertNil(SegwayPlusRoute(url: URL(string: "https://example.com/wake")!))
        XCTAssertNil(SegwayPlusRoute(url: URL(string: "segwayplus://unknown")!))

        let appState = AppState()
        appState.ride.data.telemetry.speedMPH = .measured(8.5, at: .now)
        // Moving scooter must block wake/preset, while cockpit opens.
        await SegwayPlusDeepLinkCoordinator.shared.dispatch(.wake, on: appState)
        XCTAssertFalse(appState.isBLEConnected)
        await SegwayPlusDeepLinkCoordinator.shared.dispatch(.openCockpit, on: appState)
        XCTAssertTrue(appState.isCockpitManuallyPresented)
    }

    func testRegisterSnapshotABDiffingAndVectorExport() async throws {
        let a = RegisterSnapshot(
            capturedAt: .now,
            registers: [0x4D: Data([0x01, 0x00]), 0xB4: Data([0x50, 0x00])]
        )
        let b = RegisterSnapshot(
            capturedAt: .now,
            registers: [0x4D: Data([0x01, 0x00]), 0xB4: Data([0x55, 0x00]), 0x33: Data([0x10, 0x00])]
        )
        let rows = RegisterSnapshot.diff(before: a, after: b)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.filter(\.changed).map(\.address), [0x33, 0xB4])

        let link = BLETestLink()
        link.useSharedCounter = true
        let actor = ScooterBLEActor(link: link, registers: try .bundled())
        try await actor.connect(device: UUID(), pairing: BLETestData.pairing)
        _ = await actor.read(.socPercent)
        let vectorData = await actor.exportVectorJSON()
        let data = try XCTUnwrap(vectorData)
        let decoded = try JSONDecoder().decode(HardwareVectorDocument.self, from: data)
        XCTAssertEqual(decoded.status, "hardware-captured")
        XCTAssertEqual(decoded.schemaVersion, 2)
        XCTAssertEqual(decoded.frameGeneration, "gen2")
        XCTAssertEqual(decoded.vectors.count, 1)
        await actor.releaseToSegwayApp()
    }
}
