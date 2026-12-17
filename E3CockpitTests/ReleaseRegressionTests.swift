import SwiftUI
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
        telemetry.speedMPH = .measured(0.1, at: .now)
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

    func testPhoneLayouts() throws {
        let ride = CockpitRide()
        for width in [320, 390, 430] {
            let size = CGSize(width: width, height: width == 320 ? 548 : 760)
            try render(ParkedDashboardView(send: { _ in }, openCockpit: {}), size, "Parked")
            try render(CockpitHUDView(ride: ride, exit: {}), size, "Cockpit")
        }
        ride.data.connected = true
        ride.data.telemetry.speedMPH = .measured(12, at: .now)
        ride.data.telemetry.stateOfChargePercent = .measured(70, at: .now)
        try render(CockpitHUDView(ride: ride, exit: {}), CGSize(width: 390, height: 760), "Moving")
        try render(CockpitHUDView(ride: ride, exit: {}), CGSize(width: 760, height: 320), "Landscape")
    }

    private func render(_ content: some View, _ size: CGSize, _ title: String) throws {
        let host = UIHostingController(rootView: content.preferredColorScheme(.dark))
        host.view.frame = CGRect(origin: .zero, size: size)
        host.view.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(size: size).image { context in
            host.view.layer.render(in: context.cgContext)
        }
        let data = try XCTUnwrap(image.pngData())
        XCTAssertGreaterThan(data.count, 1000)
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        attachment.name = "\(title)-\(Int(size.width)).png"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
