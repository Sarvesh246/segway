import XCTest
@testable import E3Cockpit

final class Audit9CategoryTests: XCTestCase {
    @MainActor
    func testNavigationCameraControllerAdaptiveZoomAndPause() {
        let controller = NavigationCameraController()
        let rider = GeoCoordinate(latitude: 30.615, longitude: -96.342)

        XCTAssertTrue(controller.isAutoFollowing)
        controller.updateHeading(gpsCourse: 90, compassHeading: nil, speedMPH: 15)
        let cruising = controller.pose(
            rider: rider, speedMPH: 15, distanceToTurnMeters: 300, isWalkingLeg: false, isNavigating: true
        )
        XCTAssertEqual(cruising.pitch, 60, accuracy: 0.1)
        XCTAssertGreaterThanOrEqual(cruising.appleDistance, 320)
        XCTAssertLessThanOrEqual(cruising.googleZoom, 17.8)
        XCTAssertGreaterThan(rider.distance(to: cruising.center), 35)

        let turnApproach = controller.pose(
            rider: rider, speedMPH: 10, distanceToTurnMeters: 50, isWalkingLeg: false, isNavigating: true
        )
        XCTAssertEqual(turnApproach.pitch, 52, accuracy: 0.1)
        XCTAssertEqual(turnApproach.appleDistance, 180, accuracy: 1)
        XCTAssertEqual(Double(turnApproach.googleZoom), 19.0, accuracy: 0.1)

        controller.pauseAutoFollow()
        XCTAssertFalse(controller.isAutoFollowing)
        controller.recenter()
        XCTAssertTrue(controller.isAutoFollowing)
    }

    func testExploreBubbleBuilderFallbackPerimeter() {
        let origin = GeoCoordinate(latitude: 30.615, longitude: -96.342)
        let roundTrip = ExploreBubbleBuilder.build(
            origin: origin,
            bands: nil,
            fallbackOneWayMiles: .estimated(8.0, confidence: 0.8, sampleCount: 3),
            mode: .roundTrip
        )
        let oneWay = ExploreBubbleBuilder.build(
            origin: origin,
            bands: nil,
            fallbackOneWayMiles: .estimated(8.0, confidence: 0.8, sampleCount: 3),
            mode: .oneWay
        )
        XCTAssertEqual(roundTrip?.envelope.boundary.value?.count, 36)
        XCTAssertEqual(roundTrip?.radiusMiles.value ?? 0, 4.0, accuracy: 0.01)
        XCTAssertEqual(oneWay?.radiusMiles.value ?? 0, 8.0, accuracy: 0.01)
        XCTAssertTrue(roundTrip?.envelope.dashed == true)
    }

    func testOnlyMeasuredZeroAllowsStationaryControls() {
        var snapshot = ParkedSnapshot()
        snapshot.connected = true
        XCTAssertFalse(snapshot.moving)
        XCTAssertFalse(snapshot.stopped)

        snapshot.telemetry.speedMPH = .measured(0, at: .now)
        XCTAssertFalse(snapshot.moving)
        XCTAssertTrue(snapshot.stopped)

        for speed in [0.01, 0.4, 0.8] {
            snapshot.telemetry.speedMPH = .measured(speed, at: .now)
            XCTAssertTrue(snapshot.moving)
            XCTAssertFalse(snapshot.stopped)
        }
        snapshot.telemetry.speedMPH = .stale(0, lastMeasured: .distantPast)
        XCTAssertFalse(snapshot.stopped)
    }

    func testMapProviderDefaultsToAppleAndPersistsSelection() {
        let defaults = UserDefaults.standard
        let oldProvider = defaults.string(forKey: MapsConfiguration.providerKey)
        let oldGoogle = defaults.object(forKey: "maps.google")
        defer {
            if let oldProvider { defaults.set(oldProvider, forKey: MapsConfiguration.providerKey) }
            else { defaults.removeObject(forKey: MapsConfiguration.providerKey) }
            if let oldGoogle { defaults.set(oldGoogle, forKey: "maps.google") }
            else { defaults.removeObject(forKey: "maps.google") }
        }
        defaults.removeObject(forKey: MapsConfiguration.providerKey)
        defaults.removeObject(forKey: "maps.google")
        XCTAssertEqual(MapsConfiguration.currentProvider, .apple)

        MapsConfiguration.setProvider(.google)
        XCTAssertEqual(MapsConfiguration.currentProvider, .google)
        XCTAssertTrue(defaults.bool(forKey: "maps.google"))
    }
}
