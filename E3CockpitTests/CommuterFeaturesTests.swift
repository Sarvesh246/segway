import XCTest
@testable import E3Cockpit

final class CommuterFeaturesTests: XCTestCase {
    @MainActor
    func testRadarRSSIClassificationBands() {
        let rightHere = ScooterRadarService.classify(rssi: -50)
        XCTAssertEqual(rightHere.band, .rightHere)
        XCTAssertGreaterThan(rightHere.strength, 0.8)

        let warm = ScooterRadarService.classify(rssi: -72)
        XCTAssertEqual(warm.band, .warm)

        let cold = ScooterRadarService.classify(rssi: -90)
        XCTAssertEqual(cold.band, .cold)
        XCTAssertGreaterThan(cold.intervalSeconds, rightHere.intervalSeconds)

        let searching = ScooterRadarService.classify(rssi: nil)
        XCTAssertEqual(searching.band, .searching)
    }

    func testMaintenanceTrackerAndEfficiencyDelta() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let pumpDate = now.addingTimeInterval(-3 * 86_400)
        let beforeRide = makeTrip(startedAt: pumpDate.addingTimeInterval(-86_400), miles: 2.0, wh: 44.0) // 22 Wh/mi
        let afterRide = makeTrip(startedAt: pumpDate.addingTimeInterval(86_400), miles: 2.0, wh: 36.0) // 18 Wh/mi

        let log = MaintenanceLog(
            lastTirePumpAt: pumpDate,
            lastTirePumpMiles: 100,
            lastTirePSI: 45,
            lastBrakeCheckAt: pumpDate,
            lastBrakeCheckMiles: 100
        )
        let summary = MaintenanceTracker.summarize(
            odometerMiles: 215,
            records: [afterRide, beforeRide],
            log: log,
            now: now
        )
        XCTAssertEqual(summary.items.first(where: { $0.id == "tires" })?.isDue, true)
        XCTAssertEqual(summary.items.first(where: { $0.id == "brakes" })?.isDue, false)
        XCTAssertNotNil(summary.efficiencyDelta)
        XCTAssertEqual(summary.efficiencyDelta?.savedWhPerMile ?? 0, 4.0, accuracy: 0.01)
    }

    func testCommuteWeatherAdvisorRainWindowAndSunset() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let departure = now.addingTimeInterval(600)
        let rainStart = departure.addingTimeInterval(15 * 60)
        let current = WeatherSample(
            start: now, end: now.addingTimeInterval(900), fetchedAt: now,
            source: .openMeteo, fahrenheit: 72, windMPH: 5, windFromDegrees: 180,
            precipitationProbability: 70, precipitationMM: 0.5
        )
        let rainHour = WeatherSample(
            start: rainStart, end: rainStart.addingTimeInterval(3600), fetchedAt: now,
            source: .openMeteo, fahrenheit: 70, windMPH: 6, windFromDegrees: 180,
            precipitationProbability: 80, precipitationMM: 1.2
        )
        let window = WeatherWindow(
            current: .estimated(current, confidence: 1, sampleCount: 1),
            hourly: [.estimated(rainHour, confidence: 1, sampleCount: 1)]
        )
        let advice = CommuteWeatherAdvisor.evaluate(
            window: window,
            nextDeparture: departure,
            coordinate: GeoCoordinate(latitude: 30.615, longitude: -96.342),
            isHeadlightOn: false,
            isStationary: true,
            now: now
        )
        XCTAssertTrue(advice.isWetPavementActive)
        XCTAssertNotNil(advice.wetCautionText)
        XCTAssertNotNil(advice.rainWindowNudge)
        XCTAssertNotNil(advice.sunsetAt)
    }

    func testPowerWatchdogDetectsColdPackSag() {
        var t = ScooterTelemetry.unavailable(reason: "test")
        let now = Date()
        t.batteryVoltage = .measured(33.0, at: now)
        t.stateOfChargePercent = .measured(70, at: now)
        t.batteryTemperatureCelsius = .measured(6, at: now)
        t.powerWatts = .measured(520, at: now)
        let assessment = PowerWatchdog.evaluate(telemetry: t, upcomingGradePercent: 8.0)
        XCTAssertEqual(assessment?.level, .critical)
    }

    func testCommuteROILedgerMath() {
        let now = Date()
        let r1 = makeTrip(startedAt: now.addingTimeInterval(-3600), miles: 3.0, wh: 54.0)
        let r2 = makeTrip(startedAt: now.addingTimeInterval(-7200), miles: 2.0, wh: 36.0)
        let roi = CommuteROILedger.summarize(records: [r1, r2])
        XCTAssertEqual(roi.rideCount, 2)
        XCTAssertEqual(roi.totalMiles, 5.0, accuracy: 0.01)
        XCTAssertGreaterThan(roi.timeSavedMinutesVsWalk, 40)
        XCTAssertGreaterThan(roi.estimatedSavingsVsUberUSD, 10)
        XCTAssertEqual(roi.costPerFullChargeUSD, 0.058, accuracy: 0.01)
    }

    func testCampusGeofencePenaltyAndApproach() {
        let center = GeoCoordinate(latitude: 30.6150, longitude: -96.3420)
        let zone = CampusGeofenceZone(
            name: "MSC Construction",
            kind: .construction,
            latitude: center.latitude,
            longitude: center.longitude,
            radiusMeters: 40,
            avoidInRouting: true
        )
        let penalty = CampusGeofenceStore.routePenaltySeconds(for: [center], zones: [zone])
        XCTAssertEqual(penalty, 240, accuracy: 0.1)
    }

    @MainActor
    func testHapticCueMapping() {
        XCTAssertEqual(HapticNavigationEngine.cue(forInstruction: "Turn right onto Joe Routt Blvd"), .turnRight)
        XCTAssertEqual(HapticNavigationEngine.cue(forInstruction: "Turn left at the quad"), .turnLeft)
        XCTAssertEqual(HapticNavigationEngine.cue(forInstruction: "Arriving at bike rack"), .warningOrArrival)
    }

    func testTripReplayGPXExport() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let sample = RideReplaySample(
            index: 0, timestamp: now, elapsedSeconds: 0,
            latitude: 30.615, longitude: -96.342,
            speedMPH: 14.5, powerWatts: 380, voltageVolts: 39.2, gradePercent: 1.5, batteryPercent: 88
        )
        let gpx = TripReplayCodec.exportGPX(tripName: "Campus & Back", samples: [sample])
        XCTAssertTrue(gpx.contains("<name>Campus &amp; Back</name>"))
        XCTAssertTrue(gpx.contains("lat=\"30.615000\""))
        XCTAssertTrue(gpx.contains("<watts>380</watts>"))
    }

    @MainActor
    func testAntiTheftLockedMotionAndTetherAlert() {
        struct NoopNotifier: LocalNotificationPosting {
            func postImmediate(id: String, title: String, body: String, category: LocalNotificationCategory, criticalSound: Bool) async {}
            func schedule(id: String, title: String, body: String, at date: Date, category: LocalNotificationCategory) async {}
        }
        let defaults = UserDefaults(suiteName: "AntiTheftTests.\(UUID().uuidString)")!
        let watch = AntiTheftWatchService(defaults: defaults, notifier: NoopNotifier())
        watch.isMotionWatchEnabled = true
        watch.isTetherAlarmEnabled = true

        var t = ScooterTelemetry.unavailable(reason: "test")
        let now = Date()
        t.isLocked = .measured(true, at: now)
        t.speedMPH = .measured(3.2, at: now)
        let moveEvent = watch.evaluateTelemetry(t, now: now)
        XCTAssertEqual(moveEvent?.kind, .lockedMotion)

        let tetherEvent = watch.handleUnexpectedDisconnect(
            wasLocked: true,
            wasExpectedPowerOff: false,
            now: now.addingTimeInterval(60)
        )
        XCTAssertEqual(tetherEvent?.kind, .tetherDropped)
    }

    func testClockSyncLittleEndianBytes() {
        let bytes = ScooterBLEActor.littleEndianBytes(0x12345678)
        XCTAssertEqual(Array(bytes), [0x78, 0x56, 0x34, 0x12])
    }

    func testSegwayPlusDeepLinkRoutes() {
        XCTAssertEqual(SegwayPlusRoute(url: URL(string: "segwayplus://lock")!), .lock)
        XCTAssertEqual(SegwayPlusRoute(url: URL(string: "segwayplus://wake-unlock")!), .wakeAndUnlock)
        XCTAssertEqual(SegwayPlusRoute(url: URL(string: "segwayplus://lock-park")!), .lockAndPark)
        XCTAssertEqual(SegwayPlusRoute(url: URL(string: "segwayplus://next-class")!), .navigateNextClass)
    }

    private func makeTrip(startedAt: Date, miles: Double, wh: Double) -> TripRecord {
        let actual = TripMetrics(
            arrival: .measured(startedAt.addingTimeInterval(miles / 12.0 * 3600), at: startedAt),
            energyWh: .measured(wh, at: startedAt),
            arrivalSoCPercent: .measured(75, at: startedAt)
        )
        let record = TripRecord(
            rideStartedAt: startedAt,
            predicted: TripMetrics.unavailable(reason: "test"),
            actual: actual
        )
        record.distanceMiles = .measured(miles, at: startedAt)
        return record
    }
}
