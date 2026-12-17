#if DEBUG
import XCTest
@testable import E3Cockpit

final class TripPlanningTests: XCTestCase {
    func testTemplatesAndDriveFix() async throws {
        try await MainActor.run {
            let session = CampusPlanningPreview.makeRide().planning
            let initial = try XCTUnwrap(session.result)
            let fix = try XCTUnwrap(initial.feasibility.relaxationProposals.first)
            let before = try XCTUnwrap(initial.feasibility.minimumSoCPercent.value)
            XCTAssertEqual(initial.returnGains[fix.id]?.value, 9)
            session.recalculate?(.apply(fix))
            let after = try XCTUnwrap(session.result?.feasibility.minimumSoCPercent.value)
            XCTAssertEqual(after - before, 9, accuracy: 0.001)
            XCTAssertEqual(session.result?.feasibility.status, .feasible)
            XCTAssertEqual(session.templates.count, 3)
            for template in session.templates {
                session.recalculate?(.load(template))
                XCTAssertEqual(session.result?.plan.visits.map(\.stop), template.stops)
            }
        }
    }

    func testFixedDeadlineStaysInPlaceWhenFlexibleStopsMove() async throws {
        try await MainActor.run {
            let session = CampusPlanningPreview.makeRide().planning
            let plan = try XCTUnwrap(session.result?.plan)
            var stops = plan.visits.map(\.stop)
            guard stops.count == 3 else { return XCTFail("Expected three campus stops") }
            stops.swapAt(0, 1)
            session.reorder(stops)
            XCTAssertEqual(session.result?.plan, plan)
            stops = Array(plan.visits.map(\.stop).reversed())
            session.reorder(stops)
            XCTAssertEqual(session.result?.plan.visits.map(\.stop), stops)
            XCTAssertTrue(session.result?.feasibility.affectedConstraints.contains(
                .deadline(stopID: stops[1].id)
            ) == true)
        }
    }
}
#endif
