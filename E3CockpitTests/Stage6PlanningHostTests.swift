import XCTest
@testable import E3Cockpit

@MainActor
final class Stage6PlanningHostTests: XCTestCase {
    func testLaunchLoadsPreferredTemplateAndPopulatesReachabilityAndResult() async {
        let origin = GeoCoordinate(latitude: 30.6152, longitude: -96.3429)
        let stop = StopNode(title: "ZACH", coordinate: GeoCoordinate(latitude: 30.6207, longitude: -96.3385), dwellDuration: 300)
        let preferred = TripTemplate(name: "Morning", stops: [stop], origin: origin, preferredRideMode: .drive)
        preferred.isPreferred = true
        let other = TripTemplate(name: "Other", stops: [stop], origin: origin, preferredRideMode: .eco)

        let ride = CockpitRide()
        ride.data.telemetry.stateOfChargePercent = .measured(80, at: .now)
        ride.data.connected = true

        let host = Stage6PlanningHost()
        await host.launchIfNeeded(ride: ride, templates: [other, preferred], profile: nil, apiKey: nil)

        XCTAssertEqual(ride.planning.templates.count, 2)
        XCTAssertEqual(ride.planning.result?.plan.visits.map(\.stop.title), ["ZACH"])
        XCTAssertEqual(ride.planning.result?.feasibility.status, .feasible)
        XCTAssertNotNil(ride.planning.maps[.roundTrip]?.bands)
        XCTAssertNotNil(ride.planning.maps[.oneWay]?.bands)
        XCTAssertNotNil(ride.planning.maps[.reserve]?.bands)
        XCTAssertNotNil(ride.planning.recalculate)
    }

    func testInfeasibleTemplateProducesFeasibilitySolverProposal() async {
        let origin = GeoCoordinate(latitude: 30.6152, longitude: -96.3429)
        let farStop = StopNode(title: "Far", coordinate: GeoCoordinate(latitude: 30.6600, longitude: -96.3000), dwellDuration: 60)
        let template = TripTemplate(name: "Low Battery", stops: [farStop], origin: origin, preferredRideMode: .sport)
        template.isPreferred = true

        let ride = CockpitRide()
        ride.data.telemetry.stateOfChargePercent = .measured(35, at: .now)
        ride.data.connected = true

        let host = Stage6PlanningHost()
        await host.launchIfNeeded(ride: ride, templates: [template], profile: nil, apiKey: nil)

        XCTAssertEqual(ride.planning.result?.feasibility.status, .infeasible)
        XCTAssertFalse(ride.planning.result?.feasibility.relaxationProposals.isEmpty ?? true)
    }
}
