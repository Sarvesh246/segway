import XCTest
@testable import E3Cockpit

@MainActor
final class MultiStopPlannerTests: XCTestCase {
    private typealias F = Phase5Fixture

    func testBackwardPreparationAndExactDeadlineReserveEquality() async throws {
        let stop = F.stop("Class", due: 900)
        let costs = F(path: { _, stop, _ in F.access(stop, ride: 600, walk: 90, back: 999, wh: 40) })
        let frame = F.frame([stop], rules: [stop.id: F.rule(stop, prep: 60, lock: 30)], costs: costs, delay: 120)
        let result = try await MultiStopPlanner().evaluate(frame)
        XCTAssertEqual(result.latestDeparture?.value, F.now.addingTimeInterval(120))
        XCTAssertEqual(result.latestWheelRoll?.value, F.now.addingTimeInterval(180))
        XCTAssertEqual(result.finish.value, F.now.addingTimeInterval(900))
        XCTAssertEqual(result.remainingWh[stop.id]?.value, 10)
        XCTAssertEqual(result.feasibility.status, .feasible)
    }

    func testOccupiedUntilHardConflictAndAnchoredReplay() async throws {
        let first = F.stop("Class", due: 60)
        let next = F.stop("Deadline", due: 360)
        let costs = F(path: { _, stop, _ in F.access(stop, back: 60, wh: 10) })
        let rules = [first.id: F.rule(first, occupied: 300), next.id: F.rule(next)]
        let base = try await MultiStopPlanner().evaluate(F.frame([first, next], rules: rules, costs: costs))
        XCTAssertTrue(base.occupiedConflict)
        XCTAssertNil(base.latestDeparture?.value)
        XCTAssertEqual(base.plan.visits[0].departure.value, F.now.addingTimeInterval(300))
        XCTAssertEqual(base.feasibility.status, .infeasible)

        let suffix = F.frame([next], rules: [next.id: F.rule(next)], costs: costs, delay: 300, charge: 25)
        let resumed = try await MultiStopPlanner().resume(.init(revision: base.revision,
                                                                completed: [base.plan.visits[0]], remaining: suffix))
        XCTAssertEqual(resumed.revision, suffix.revision)
        XCTAssertEqual(resumed.plan.visits.first, base.plan.visits.first)
        XCTAssertEqual(resumed.finish.value, F.now.addingTimeInterval(360))
        XCTAssertEqual(resumed.remainingWh[next.id]?.value, 15)
        XCTAssertEqual(resumed.plan.totalEnergyWh.value, 10)
        XCTAssertEqual(resumed.feasibility.status, .feasible)
    }

    func testOrderCannotCrossFixedStopAndChecksBothLegs() async throws {
        let first = F.stop("First")
        let second = F.stop("Second")
        let anchor = F.stop("Anchor", due: 1_000)
        let final = F.stop("Final")
        let stops = [first, second, anchor, final]
        let rules = Dictionary(uniqueKeysWithValues: stops.map { ($0.id, F.rule($0)) })
        let costs = F(path: { previous, stop, _ in
            let costly = previous == nil && stop.id == first.id
            return F.access(stop, ride: costly ? 200 : 40, wh: costly ? 15 : 2)
        })
        XCTAssertFalse(FlexibleOrders(stops).allows([final, second, anchor, first]))
        let result = try await MultiStopPlanner().optimize(F.frame(stops, rules: rules, costs: costs))
        XCTAssertEqual(result.plan.visits.map { $0.id }, [second.id, first.id, anchor.id, final.id])
        XCTAssertEqual(result.plan.totalEnergyWh.value, 8)
    }

    func testStaleScheduleAndUnreachableSuffix() async throws {
        let first = F.stop("First")
        let second = F.stop("Second")
        let stale = F.now.addingTimeInterval(-300)
        let rule = VisitRule(deadline: nil, occupiedUntil: nil, prep: .stale(30, lastMeasured: stale),
                             lock: F.estimate(0), minimumDwell: F.estimate(0), optionalPriority: nil, substitutes: [])
        let pending = F.frame([first], rules: [first.id: rule])
        let predicted = try await MultiStopPlanner().evaluate(pending)
        XCTAssertEqual(predicted.feasibility.status, .undetermined)
        XCTAssertEqual(predicted.finish.provenance, .stale(lastMeasured: stale))

        let disconnected = F(path: { _, _, _ in throw NavigationFailure.noRoute })
        let frame = F.frame([first, second], rules: [first.id: rule, second.id: F.rule(second)], costs: disconnected)
        let result = try await MultiStopPlanner().evaluate(frame)
        XCTAssertEqual(result.feasibility.status, .infeasible)
        XCTAssertEqual(result.feasibility.affectedConstraints, [.route(stopID: first.id)])
        XCTAssertNil(result.plan.visits[1].arrival.value)
        XCTAssertNil(result.plan.visits[1].remainingSoCPercent.value)
    }
}
