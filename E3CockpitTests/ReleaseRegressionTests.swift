import SwiftUI
import SwiftData
import XCTest
@testable import E3Cockpit

@MainActor
final class ReleaseRegressionTests: XCTestCase {
    func testKeyPrecedenceAndUnresolvedBuildVariable() {
        XCTAssertNil(MapsConfiguration.resolve(stored: "  ", bundled: "$(GOOGLE_MAPS_API_KEY)"))
        XCTAssertEqual(MapsConfiguration.resolve(stored: " saved ", bundled: "bundle"), "saved")
        XCTAssertEqual(MapsConfiguration.resolve(stored: nil, bundled: " bundle "), "bundle")
    }

    func testConnectedWithoutZeroSpeedCannotWrite() {
        let state = AppState()
        state.markBLEConnected()
        XCTAssertTrue(state.isWriteLocked)
        var telemetry = ScooterTelemetry.unavailable(reason: "Test")
        telemetry.speedMPH = .measured(1.0, at: .now)
        state.applyLiveTelemetry(telemetry)
        state.handle(.open(.battery))
        XCTAssertNil(state.activeDrawer)
        XCTAssertTrue(state.isWriteLocked)
        XCTAssertEqual(state.routeMode, .cockpit)
    }

    func testRepeatedStopDoesNotTrapOrPublishPlan() async {
        let origin = GeoCoordinate(latitude: 30.6152, longitude: -96.3429)
        let stop = StopNode(title: "Library", coordinate: origin, dwellDuration: 300)
        let template = TripTemplate(name: "Repeated", stops: [stop, stop], origin: origin, preferredRideMode: .drive)
        let ride = CockpitRide()
        ride.data.connected = true
        ride.data.telemetry.stateOfChargePercent = .measured(80, at: .now)
        await Stage6PlanningHost().launchIfNeeded(ride: ride, templates: [template], profile: nil, apiKey: nil)
        XCTAssertNil(ride.planning.result)
    }

    func testDisconnectClearsRangeBands() async {
        let ride = CockpitRide()
        let host = Stage6PlanningHost()
        ride.data.connected = true
        ride.data.telemetry.stateOfChargePercent = .measured(80, at: .now)
        await host.refreshReachability(ride: ride, profile: nil)
        XCTAssertNotNil(ride.planning.maps[.oneWay]?.bands)
        ride.data.connected = false
        await host.refreshReachability(ride: ride, profile: nil)
        XCTAssertNil(ride.planning.maps[.oneWay]?.bands)
    }

    func testPhoneLayouts() async throws {
        let ride = CockpitRide()
        ride.send = { _ in }
        for width in [320, 390, 430] {
            let size = CGSize(width: width, height: width == 320 ? 548 : 760)
            try await render(ParkedDashboardView(send: { _ in }, openCockpit: {}), size, "Parked")
            try await render(CockpitHUDView(ride: ride, exit: {}), size, "Cockpit")
        }
        let store = try ModelContainer(for: IntelligenceProfile.self, TripTemplate.self, ParkingSpot.self, TripRecord.self,
                                       configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let phone = CGSize(width: 390, height: 760)
        try await render(ParkedDashboardView(send: { _ in }, openCockpit: {})
            .dynamicTypeSize(.accessibility2), phone, "LargeText")
        try await render(BatteryHealthView(ride: ride).modelContainer(store), phone, "Battery")
        try await render(ControlsPresetsSheet(ride: ride), CGSize(width: 320, height: 548), "Controls")
        try await render(ControlsPresetsSheet(ride: ride), phone, "Controls")
        try await render(ControlsPresetsSheet(ride: ride).environment(\.colorScheme, .light), phone, "Controls-Light")
        try await render(SettingsSheet(appState: AppState()), phone, "Settings")
        try await render(SettingsSheet(appState: AppState()), CGSize(width: 390, height: 2400), "SettingsFull")
        try await render(RegisterLabView(appState: AppState()), CGSize(width: 390, height: 1100), "Lab")
        try await render(SettingsSheet(appState: AppState()), CGSize(width: 320, height: 548), "SettingsSmall")
        try await render(ScooterMapView(ride: ride).modelContainer(store), phone, "Map")
        let mapPreview = CockpitRide()
        mapPreview.guidanceID = UUID() // Simulate the route owning location updates.
        mapPreview.camera = .measured(.init(target: .init(latitude: 30.6151563, longitude: -96.3428973)), at: .now)
        try await render(ScooterMapView(ride: mapPreview).modelContainer(store), phone, "Campus")
        try await render(ScooterMapView(ride: mapPreview).modelContainer(store),
                         CGSize(width: 760, height: 320), "OverviewLandscape")
        try await render(DestinationSearch(ride: mapPreview).modelContainer(store), phone, "Search")
        let origin = try XCTUnwrap(mapPreview.riderPosition)
        let corner = origin.offset(meters: 350, bearingDegrees: 0)
        let end = corner.offset(meters: 400, bearingDegrees: 90)
        let path = TripEngine.Path(points: [origin, corner, end], steps: [], seconds: 170, miles: 0.47)
        let stage = TripEngine.Stage(stop: .init(title: "Library", coordinate: end), rackID: nil,
                                     rackName: "Library", rack: end, ride: path, walk: nil, back: nil)
        let preview = RoutePreviewMap(origin: origin, stages: [stage])
        XCTAssertTrue(preview.layers.fitPoints.contains(corner))
        try await render(preview, CGSize(width: 320, height: 240), "RoutePreview")
        try await render(RideMap(camera: mapPreview.trackingCamera, layers: preview.layers,
                                 interactive: false, riding: true, riderPosition: origin), phone, "Navigation")
        try await render(RideMap(camera: .init(target: end, tilt: 0),
                                 layers: .init(racks: [.init(title: "Saved rack", coordinate: end)]),
                                 interactive: false), CGSize(width: 320, height: 168), "Parking")
        ride.data.connected = true
        ride.data.telemetry.rideMode = .measured(.drive, at: .now)
        ride.data.telemetry.powerWatts = .measured(420, at: .now)
        ride.positiveMeansDraw = true
        ride.thermal = .measured(.normal, at: .now)
        ride.data.reserve = .estimated(15, confidence: 0.5, sampleCount: 0)
        ride.data.telemetry.isScooterAwake = .measured(true, at: .now)
        ride.data.telemetry.speedMPH = .measured(0, at: .now)
        ride.data.telemetry.isLocked = .measured(false, at: .now)
        ride.data.telemetry.ambient.enabled = .measured(true, at: .now)
        ride.data.telemetry.ambient.drive = .measured(.rainbow, at: .now)
        ride.data.telemetry.stateOfChargePercent = .measured(70, at: .now)
        try await render(ParkedDashboardView(data: ride.data, send: { _ in }, openCockpit: {})
            .dynamicTypeSize(.accessibility2), phone, "ConnectedLargeText")
        for width in [320, 390, 430] {
            try await render(ParkedDashboardView(data: ride.data, send: { _ in }, openCockpit: {}),
                             CGSize(width: width, height: width == 320 ? 548 : 760), "Connected")
        }
        var standby = ParkedSnapshot()
        standby.connected = true
        standby.telemetry.isScooterAwake = .measured(false, at: .now)
        standby.telemetry.isLocked = .measured(true, at: .now)
        try await render(ParkedDashboardView(data: standby, send: { _ in }, openCockpit: {}), phone, "Standby")
        try await render(ControlsPresetsSheet(ride: ride), phone, "Lights")
        ride.data.telemetry.speedMPH = .measured(0.4, at: .now)
        try await render(CockpitHUDView(ride: ride, exit: {}), phone, "Crawl")
        ride.data.connected = false
        try await render(CockpitHUDView(ride: ride, exit: {}), phone, "SignalLost")
        ride.data.connected = true
        ride.data.telemetry.speedMPH = .measured(12, at: .now)
        ride.data.telemetry.stateOfChargePercent = .measured(70, at: .now)
        try await render(CockpitHUDView(ride: ride, exit: {}), CGSize(width: 390, height: 760), "Moving")
        try await render(CockpitHUDView(ride: ride, exit: {}), CGSize(width: 760, height: 320), "Landscape")
        try await renderCopilot(ride, phone)
    }

    /// The chat with its result cards, and the ride summary, for visual review.
    private func renderCopilot(_ parked: CockpitRide, _ phone: CGSize) async throws {
        parked.data.telemetry.speedMPH = .measured(0, at: .now)
        parked.data.telemetry.batteryVoltage = .measured(39.4, at: .now)
        parked.data.telemetry.cellGroupVoltages = .measured([3.94, 3.95, 3.93, 3.96, 3.95], at: .now)
        let report = CopilotReportBuilder.build(ride: parked, settings: nil, metric: false)
        var reply = CopilotEntry(message: .init(role: .assistant, text: "Here’s everything your scooter is reporting.", createdAt: .now))
        reply.cards = [.init(card: .report(report))]
        parked.copilot.entries = [
            .init(message: .init(role: .rider, text: "Full scooter report", createdAt: .now)), reply
        ]
        try await render(CopilotSheetView(ride: parked), CGSize(width: 390, height: 1400), "CopilotReport")
        var done = CopilotEntry(message: .init(role: .assistant, text: "", createdAt: .now))
        done.cards = [
            .init(card: .status(.lock, .done("Your scooter is locked."))),
            .init(card: .confirm(.powerOff)),
            .init(card: .places([.init(id: "1", title: "Kroger Marketplace",
                                       coordinate: .init(latitude: 30.62, longitude: -96.34), distance: "1.2 mi")]))
        ]
        // A second ride: the first sheet clears its chat as it goes away.
        let other = CockpitRide()
        other.copilot.entries = [
            .init(message: .init(role: .rider, text: "Lock my scooter", createdAt: .now)), done
        ]
        try await render(CopilotSheetView(ride: other), phone, "CopilotActions")
        let summary = RideSummary(
            id: UUID(), startedAt: .now.addingTimeInterval(-700), endedAt: .now,
            distanceMiles: .measured(1.84, at: .now), startSoCPercent: .measured(78, at: .now),
            endSoCPercent: .measured(69, at: .now), energyWh: .estimated(31, confidence: 0.6, sampleCount: 3),
            comparison: RideComparison(TripRecord(
                rideStartedAt: .now, predicted: .unavailable(reason: "None"), actual: .unavailable(reason: "None"),
                hashedSegmentIDs: [], rideMode: .unavailable(reason: "None"), context: TripContext(planID: nil)))
        )
        try await render(RideSummarySheet(summary: summary), phone, "RideSummary")
        try await render(ParkedDashboardView(send: { _ in }, openCockpit: {}), phone, "Unpaired")
    }

    private func render(_ content: some View, _ size: CGSize, _ title: String) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let parent = UIViewController()
        window.rootViewController = parent
        window.isHidden = false
        defer { window.isHidden = true }
        let host = UIHostingController(rootView: content.environment(\.colorScheme, .dark))
        host.safeAreaRegions = []
        parent.addChild(host)
        parent.view.addSubview(host.view)
        host.view.frame = CGRect(origin: .zero, size: size)
        host.didMove(toParent: parent)
        try await Task.sleep(for: .milliseconds(["Campus", "OverviewLandscape", "RoutePreview", "Navigation", "Parking"].contains(title) ? 4000 : 250))
        host.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
        }
        let data = try XCTUnwrap(image.pngData())
        // Uniform backgrounds compress to a small fraction of the pixel count.
        XCTAssertGreaterThan(data.count, Int(image.size.width * image.size.height * image.scale * image.scale / 65))
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        attachment.name = "\(title)-\(Int(size.width)).png"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
