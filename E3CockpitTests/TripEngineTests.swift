import XCTest
@testable import E3Cockpit

final class TripEngineTests: XCTestCase {
    func testWaitForClassAndCheckReserveAndDeadline() {
        let now = Date(timeIntervalSince1970: 100)
        let point = GeoCoordinate(latitude: 30, longitude: -96)
        let leg = TripEngine.Path(points: [], steps: [], seconds: 60, miles: 1)
        let classStop = StopNode(title: "Class", coordinate: point,
                                 timing: .fixedDeadline(now.addingTimeInterval(600)), dwellDuration: 900)
        let stage = TripEngine.Stage(stop: classStop, rackID: "rack", rackName: "Rack", rack: point,
                                     ride: leg, walk: leg, back: leg, endsAt: now.addingTimeInterval(1500))
        let battery = TripEngine.Battery(charge: .measured(80, at: now), mode: .measured(.drive, at: now),
            capacity: .measured(150, at: now), rates: .init(), reserve: .measured(65, at: now))
        let result = TripEngine.solve(title: "Class", origin: point, stages: [stage], battery: battery, now: now)
        XCTAssertEqual(result.latest.value, now.addingTimeInterval(480))
        XCTAssertEqual(result.card.plan.visits.first?.departure.value, now.addingTimeInterval(1500))
        XCTAssertEqual(result.card.feasibility.minimumSoCPercent.value, 70)
        XCTAssertEqual(result.card.feasibility.status, .feasible)
        let missed = TripEngine.solve(title: "Two", origin: point, stages: [stage, stage], battery: battery, now: now)
        XCTAssertEqual(missed.card.feasibility.status, .infeasible)
        XCTAssertTrue(missed.card.feasibility.affectedConstraints.contains(.reserve))
        XCTAssertTrue(missed.card.feasibility.affectedConstraints.contains(.deadline(stopID: classStop.id)))
    }

    func testErrandsRespectDueDayAndProximity() {
        let origin = GeoCoordinate(latitude: 30, longitude: -96)
        let now = Date.now
        let later = StopNode(title: "Later", coordinate: origin, timing: .fixedDeadline(now.addingTimeInterval(172800)))
        let far = StopNode(title: "Far", coordinate: .init(latitude: 31, longitude: -96), timing: .fixedDeadline(now))
        let near = StopNode(title: "Near", coordinate: origin, timing: .fixedDeadline(now))
        XCTAssertEqual(TripEngine.ordered([later, far, near], from: origin), [near, far, later])
    }
}
