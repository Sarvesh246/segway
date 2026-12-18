import MapKit
import UIKit
import XCTest
@testable import E3Cockpit

@MainActor
final class MapBehaviorTests: XCTestCase {
    let start = GeoCoordinate(latitude: 30.615, longitude: -96.342)

    func testRiderStaysAtFixWhileCameraLooksAheadAndGPSExpires() throws {
        let ride = CockpitRide()
        let session = MapLiveSession()
        let tracker = LiveTripTracker(ride: ride, location: TripFixture())
        tracker.startTracking()
        tracker.ingestLocation(start, at: .now, course: 90, accuracy: 5,
                               telemetry: ride.data.telemetry, connected: false)
        XCTAssertEqual(ride.trackingCamera.bearing, 90, accuracy: 0.01)
        XCTAssertGreaterThan(ride.trackingCamera.target.longitude, start.longitude)
        XCTAssertEqual(ride.overviewCamera.target, start)
        XCTAssertEqual(ride.riderPosition, start)
        let map = MKMapView()
        let bridge = AppleMapBridgeView.Coordinator()
        bridge.updateRider(ride.riderPosition, on: map)
        let rider = try XCTUnwrap(bridge.rider)
        XCTAssertNotNil(bridge.mapView(map, viewFor: rider)?.image)
        XCTAssertEqual(rider.coordinate.latitude, start.latitude)
        let next = start.offset(meters: 20, bearingDegrees: 90)
        bridge.updateRider(next, on: map)
        XCTAssertTrue(bridge.rider === rider)
        XCTAssertEqual(rider.coordinate.longitude, next.longitude)
        session.overview.pauseAutoFollow()
        XCTAssertFalse(session.overview.isAutoFollowing)
        XCTAssertTrue(ride.cameraController.isAutoFollowing)
        ride.guidanceID = UUID()
        session.recenter(ride: ride)
        XCTAssertTrue(session.overview.isAutoFollowing)
        let live = session.refreshToken(ride: ride, templates: [], sdkActive: false)
        ride.locationLost()
        XCTAssertNil(ride.riderPosition)
        XCTAssertNotEqual(live, session.refreshToken(ride: ride, templates: [], sdkActive: false))
        bridge.updateRider(ride.riderPosition, on: map)
        XCTAssertNil(bridge.rider)
        XCTAssertTrue(map.annotations.isEmpty)
    }

    func testCameraFollowsUntilPanAndRecenterOverridesAnUnchangedFix() {
        let previous = GoogleMapBridgeView.Camera(target: start)
        let next = GoogleMapBridgeView.Camera(target: start.offset(meters: 40, bearingDegrees: 180))
        let controller = NavigationCameraController()
        XCTAssertTrue(previous.shouldMove(from: nil, recentered: false, tracking: false, following: false))
        XCTAssertTrue(next.shouldMove(from: previous, recentered: false, tracking: true, following: true))
        XCTAssertFalse(next.shouldMove(from: previous, recentered: false, tracking: false, following: true))

        let map = MKMapView()
        let coordinator = AppleMapBridgeView.Coordinator()
        coordinator.cameraController = controller
        let content = UIView()
        map.addSubview(content)
        content.addGestureRecognizer(ActivePan())
        coordinator.programmaticChange = true
        coordinator.mapView(map, regionWillChangeAnimated: true)
        XCTAssertTrue(controller.isAutoFollowing)
        coordinator.programmaticChange = false
        coordinator.mapView(map, regionWillChangeAnimated: false)
        XCTAssertFalse(controller.isAutoFollowing)
        XCTAssertFalse(next.shouldMove(from: previous, recentered: false, tracking: true,
                                       following: controller.isAutoFollowing))
        controller.recenter()
        XCTAssertTrue(previous.shouldMove(from: previous, recentered: true, tracking: true,
                                          following: controller.isAutoFollowing))
        XCTAssertFalse(previous.shouldMove(from: previous, recentered: false, tracking: true, following: true))
    }

    func testHeadingWrapDoesNotSpinAndBadCourseDoesNotMoveCamera() {
        let controller = NavigationCameraController()
        controller.updateHeading(gpsCourse: 359, compassHeading: nil, speedMPH: 10)
        controller.updateHeading(gpsCourse: 1, compassHeading: nil, speedMPH: 10)
        XCTAssertEqual(controller.smoothedHeading, 359.56, accuracy: 0.01)
        controller.updateHeading(gpsCourse: -1, compassHeading: nil, speedMPH: 10)
        XCTAssertEqual(controller.smoothedHeading, 359.56, accuracy: 0.01)
    }

    func testRouteProgressUsesSegmentsAndRemainingBends() throws {
        let bend = start.offset(meters: 500, bearingDegrees: 0)
        let end = bend.offset(meters: 500, bearingDegrees: 90)
        let path = TripEngine.Path(points: [start, start, bend, end], steps: [], seconds: 240, miles: 0.62)
        let halfway = start.offset(meters: 250, bearingDegrees: 0)
        let match = try XCTUnwrap(path.progress(at: halfway))
        XCTAssertLessThan(match.deviationMeters, 1)
        XCTAssertEqual(match.remainingFraction, 0.75, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(path.progress(at: end)).remainingFraction, 0, accuracy: 0.001)
        let away = halfway.offset(meters: 100, bearingDegrees: 90)
        XCTAssertGreaterThan(try XCTUnwrap(path.progress(at: away)).deviationMeters, 90)
    }

    func testGuidanceLosesAndRecoversGPSAndRecognizesArrival() throws {
        let ride = CockpitRide()
        let fixture = TripFixture()
        let provider = try fixture.connected(ride)
        defer { withExtendedLifetime(provider) {} }
        let end = start.offset(meters: 500, bearingDegrees: 0)
        let path = TripEngine.Path(points: [start, end], steps: [.init(instruction: "Continue north", end: end)],
                                   seconds: 120, miles: 0.31)
        let stage = TripEngine.Stage(stop: .init(title: "Library", coordinate: end), rackID: nil,
                                     rackName: "Library", rack: end, ride: path, walk: nil, back: nil)
        let now = Date()
        ride.camera = .measured(.init(target: start), at: now)
        let startRide = try XCTUnwrap(ride.planning.startCycling)
        XCTAssertNil(startRide(start, [stage]))
        let middle = start.offset(meters: 250, bearingDegrees: 0)
        fixture.update?(middle, now, 0, 5)
        XCTAssertEqual(try XCTUnwrap(ride.stop?.leg.distanceMiles.value), 0.155, accuracy: 0.001)
        fixture.failure?()
        XCTAssertNil(ride.stop?.leg.turn.value)
        XCTAssertNil(ride.riderPosition)
        let away = middle.offset(meters: 100, bearingDegrees: 90)
        for second in [1.0, 2.0] { fixture.update?(away, now.addingTimeInterval(second), 0, 5) }
        XCTAssertTrue(ride.stop?.leg.turn.value?.instruction.contains("Off route") == true)
        fixture.update?(middle, now.addingTimeInterval(3), 0, 5)
        XCTAssertEqual(ride.stop?.leg.turn.value?.instruction, "Continue north")
        fixture.update?(end, now.addingTimeInterval(4), 0, 5)
        XCTAssertEqual(ride.stop?.leg.turn.value?.instruction, "Arrived")
        XCTAssertEqual(ride.stop?.leg.distanceMiles.value, 0)
        ride.navigate?(.end)
        XCTAssertNil(fixture.update)
    }
}

private final class ActivePan: UIPanGestureRecognizer {
    override var state: UIGestureRecognizer.State {
        get { .changed }
        set {}
    }
}
