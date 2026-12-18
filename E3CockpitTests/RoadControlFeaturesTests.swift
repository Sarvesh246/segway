import XCTest
@testable import E3Cockpit

final class RoadControlFeaturesTests: XCTestCase {
    func testParsesOverpassNodesAndIgnoresUnknownTags() {
        let json = """
        {
          "elements": [
            {"type": "node", "id": 1, "lat": 30.6150, "lon": -96.3420, "tags": {"highway": "traffic_signals"}},
            {"type": "node", "id": 2, "lat": 30.6155, "lon": -96.3420, "tags": {"highway": "stop"}},
            {"type": "node", "id": 3, "lat": 30.6160, "lon": -96.3420, "tags": {"highway": "crossing"}},
            {"type": "node", "id": 4, "lat": 30.6165, "lon": -96.3420, "tags": {"highway": "turning_circle"}},
            {"type": "way", "id": 5, "tags": {"highway": "residential"}}
          ]
        }
        """
        let parsed = OverpassRoadControlClient.parseOverpassJSON(Data(json.utf8))
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed.map(\.kind), [.trafficSignal, .stopSign, .crosswalk])
    }

    func testProjectsOntoRouteFiltersFarNodesAndDeduplicatesSameIntersection() {
        let start = GeoCoordinate(latitude: 30.6150, longitude: -96.3420)
        let end = start.offset(meters: 300, bearingDegrees: 0)
        let route = [start, end]

        let onRoute1 = start.offset(meters: 100, bearingDegrees: 0)
        let onRouteDup = start.offset(meters: 112, bearingDegrees: 0).offset(meters: 5, bearingDegrees: 90)
        let farOff = start.offset(meters: 150, bearingDegrees: 0).offset(meters: 45, bearingDegrees: 90)
        let stopAtEnd = start.offset(meters: 250, bearingDegrees: 0)

        let raw: [RawRoadControlNode] = [
            .init(id: "traffic_signals:1", kind: .trafficSignal, coordinate: onRoute1),
            .init(id: "traffic_signals:2", kind: .trafficSignal, coordinate: onRouteDup),
            .init(id: "traffic_signals:3", kind: .trafficSignal, coordinate: farOff),
            .init(id: "stop:4", kind: .stopSign, coordinate: stopAtEnd),
        ]

        let projected = OverpassRoadControlClient.projectOntoRoute(raw, routePoints: route)
        XCTAssertEqual(projected.count, 2)
        XCTAssertEqual(projected[0].kind, .trafficSignal)
        XCTAssertEqual(projected[0].distanceAlongRouteMeters, 100, accuracy: 2.0)
        XCTAssertEqual(projected[1].kind, .stopSign)
        XCTAssertEqual(projected[1].distanceAlongRouteMeters, 250, accuracy: 2.0)
    }

    func testPolicyUsesAppleMapsStyleLightAndStopSignCues() {
        let origin = GeoCoordinate(latitude: 30.6150, longitude: -96.3420)
        let firstLight = origin.offset(meters: 100, bearingDegrees: 0)
        let turnPoint = origin.offset(meters: 220, bearingDegrees: 0)
        let steps = [TripEngine.Path.Step(instruction: "Turn right onto College Ave", end: turnPoint)]

        // Case 1: One light between rider and turn + one light at turn -> "Pass this light, then at the next light..."
        let twoLights = [
            RoadControlFeature(id: "traffic_signals:1", kind: .trafficSignal, coordinate: firstLight, distanceAlongRouteMeters: 140),
            RoadControlFeature(id: "traffic_signals:2", kind: .trafficSignal, coordinate: turnPoint, distanceAlongRouteMeters: 220),
        ]
        var p1 = ManeuverAnnouncementPolicy()
        let msg1 = p1.nextAnnouncement(
            stepIndex: 0, steps: steps, distanceToStepMeters: 115, speedMPH: 15, metric: false,
            roadControls: twoLights, currentDistanceAlongRouteMeters: 105
        )
        XCTAssertEqual(msg1?.text, "Pass this light, then at the next light, turn right onto College Ave.")

        // Case 2: Single light at the turn -> "...at the light."
        let oneLight = [twoLights[1]]
        var p2 = ManeuverAnnouncementPolicy()
        let msg2 = p2.nextAnnouncement(
            stepIndex: 0, steps: steps, distanceToStepMeters: 90, speedMPH: 15, metric: false,
            roadControls: oneLight, currentDistanceAlongRouteMeters: 130
        )
        XCTAssertTrue(msg2?.text.hasSuffix("turn right onto College Ave at the light.") == true)

        // Case 3: Stop sign at the turn -> "...at the stop sign."
        let stopOnly = [
            RoadControlFeature(id: "stop:1", kind: .stopSign, coordinate: turnPoint, distanceAlongRouteMeters: 220)
        ]
        var p3 = ManeuverAnnouncementPolicy()
        let msg3 = p3.nextAnnouncement(
            stepIndex: 0, steps: steps, distanceToStepMeters: 15, speedMPH: 10, metric: false,
            roadControls: stopOnly, currentDistanceAlongRouteMeters: 205
        )
        XCTAssertEqual(msg3?.text, "Turn right onto College Ave at the stop sign")
    }
}
