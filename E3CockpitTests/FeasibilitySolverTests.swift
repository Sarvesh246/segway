import XCTest
@testable import E3Cockpit

@MainActor
final class FeasibilitySolverTests: XCTestCase {
    private typealias F = Phase5Fixture

    func testEarlierShiftRoundsUpOnlyTheEditAndReportsExactDelta() async throws {
        let stop = F.stop("Deadline", due: 100.75)
        let frame = F.frame([stop], rules: [stop.id: F.rule(stop)], delay: 45, mode: .eco)
        let fix = try await suggestion(frame)
        guard case .leaveEarlier(let start) = fix.edits.first else { return XCTFail("Expected earlier start") }
        XCTAssertEqual(start.value, F.now.addingTimeInterval(40))
        XCTAssertEqual(fix.elapsedDeltaSeconds.value, 0)
        XCTAssertEqual(fix.energyDeltaWh.value, 0)
        XCTAssertEqual(fix.verified.feasibility.status, .feasible)
    }

    func testModeRepricesTimeAndRejectsLateEco() async throws {
        let stop = F.stop("Deadline", due: 100)
        let costs = F(path: { _, stop, mode in
            switch mode {
            case .sport: F.access(stop, ride: 40, wh: 45)
            case .drive: F.access(stop, ride: 60, wh: 38)
            case .eco: F.access(stop, ride: 120, wh: 28)
            }
        })
        let frame = F.frame([stop], rules: [stop.id: F.rule(stop)], costs: costs, mode: .sport)
        let fix = try await suggestion(frame)
        guard case .mode(.drive) = fix.edits.first else { return XCTFail("Expected Drive") }
        XCTAssertEqual(fix.elapsedDeltaSeconds.value, 20)
        XCTAssertEqual(fix.energyDeltaWh.value, -7)

        let driveCosts = F(path: { _, stop, mode in
            mode == .eco ? F.access(stop, ride: 120, wh: 28) : F.access(stop, ride: 60, wh: 45)
        })
        let drive = F.frame([stop], rules: [stop.id: F.rule(stop)], costs: driveCosts)
        guard case .exhausted = try await FeasibilitySolver().solve(drive) else {
            return XCTFail("A lower-energy mode cannot be accepted when late")
        }
    }

    func testReorderCanTradeTimeForEnergy() async throws {
        let a = F.stop("A")
        let b = F.stop("B")
        let costs = F(path: { previous, stop, _ in
            if previous == nil && stop.id == a.id { return F.access(stop, ride: 10, wh: 41) }
            return F.access(stop, ride: 20, wh: 5)
        })
        let frame = F.frame([a, b], rules: [a.id: F.rule(a), b.id: F.rule(b)], costs: costs, mode: .eco)
        let fix = try await suggestion(frame)
        guard case .order(let ids) = fix.edits.first else { return XCTFail("Expected order") }
        XCTAssertEqual(ids, [b.id, a.id])
        XCTAssertEqual(fix.elapsedDeltaSeconds.value, 10)
        XCTAssertEqual(fix.energyDeltaWh.value, -36)
    }

    func testSmallestWholeSecondTrimAndCap() async throws {
        let errand = F.stop("Errand", dwell: 25)
        let fixed = F.stop("Fixed", due: 140)
        let frame = F.frame([errand, fixed], rules: [errand.id: F.rule(errand, minimum: 5),
                                                     fixed.id: F.rule(fixed)], mode: .eco)
        let fix = try await suggestion(frame)
        guard case .dwell(let id, let dwell) = fix.edits.first else { return XCTFail("Expected trim") }
        XCTAssertEqual(id, errand.id)
        XCTAssertEqual(dwell.value, 20)
        XCTAssertEqual(fix.elapsedDeltaSeconds.value, -5)
        guard case .undetermined = try await FeasibilitySolver(trialLimit: 3).solve(frame) else {
            return XCTFail("A bounded search must report incomplete")
        }
    }

    func testVenueMustSaveBothAdjacentLegsInAggregate() async throws {
        let old = F.stop("Old")
        let final = F.stop("Fixed", due: 400)
        var farther = F.stop("Rejected")
        farther.coordinate.longitude += 0.001
        var nearer = F.stop("Accepted")
        nearer.coordinate.longitude += 0.002
        let farPoint = farther.coordinate
        let nearPoint = nearer.coordinate
        let costs = F(path: { previous, stop, _ in
            if stop.id == old.id {
                if stop.coordinate == nearPoint { return F.access(stop, wh: 3, meters: 60) }
                if stop.coordinate == farPoint { return F.access(stop, wh: 3, meters: 50) }
                return F.access(stop, wh: 40, meters: 100)
            }
            return F.access(stop, wh: 5, meters: previous?.coordinate == farPoint ? 175 : 100)
        })
        let frame = F.frame([old, final], rules: [old.id: F.rule(old, substitutes: [farther, nearer]),
                                                   final.id: F.rule(final)], costs: costs, mode: .eco)
        let fix = try await suggestion(frame)
        guard case .venue(let id, let replacement) = fix.edits.first else { return XCTFail("Expected venue") }
        XCTAssertEqual(id, old.id)
        XCTAssertEqual(replacement.id, old.id)
        XCTAssertEqual(replacement.coordinate, nearPoint)
        XCTAssertEqual(fix.energyDeltaWh.value, -37)
    }

    func testExactChargeWindowAndMissingPower() async throws {
        let stop = F.stop("Errand")
        let costs = F(path: { _, stop, _ in F.access(stop, wh: 52) })
        func frame(_ delay: Double, watts: P3<Double> = F.estimate(60)) -> PlanningFrame {
            let supply = ChargeSupply(availableFrom: F.estimate(F.now),
                                      availableUntil: F.estimate(F.now.addingTimeInterval(2_000)),
                                      netWatts: watts, ceilingPercent: F.estimate(80))
            return F.frame([stop], rules: [stop.id: F.rule(stop)], costs: costs,
                           delay: delay, mode: .eco, supply: supply)
        }
        let fix = try await suggestion(frame(720))
        guard case .precharge(let charge) = fix.edits.first else { return XCTFail("Expected precharge") }
        XCTAssertEqual(charge.addedWh.value, 12)
        XCTAssertEqual(charge.start.value, F.now)
        XCTAssertEqual(charge.end.value, F.now.addingTimeInterval(720))
        XCTAssertEqual(fix.verified.remainingWh[stop.id]?.value, 10)
        guard case .exhausted = try await FeasibilitySolver().solve(frame(719)) else {
            return XCTFail("719 seconds cannot cover 12 Wh at 60 W")
        }
        guard case .undetermined = try await FeasibilitySolver().solve(frame(720, watts: .unavailable(reason: "unknown")))
        else { return XCTFail("Unconfirmed charging power cannot establish feasibility") }
    }

    func testSingleDropBeatsPairAndPairCanRepairIndependentFailures() async throws {
        let optional = F.stop("Optional")
        let fixed = F.stop("Deadline", due: 210)
        let costs = F(path: { _, stop, mode in
            F.access(stop, ride: 90, wh: mode == .eco ? 15 : 30)
        })
        let baseRules = [optional.id: F.rule(optional), fixed.id: F.rule(fixed)]
        let pair = try await suggestion(F.frame([optional, fixed], rules: baseRules, costs: costs, delay: 60))
        XCTAssertEqual(pair.edits.count, 2)
        guard case .leaveEarlier = pair.edits[0], case .mode(.eco) = pair.edits[1] else {
            return XCTFail("Expected earlier start and Eco")
        }
        let drop = try await suggestion(F.frame([optional, fixed],
                                                rules: [optional.id: F.rule(optional, priority: 0),
                                                        fixed.id: F.rule(fixed)],
                                                costs: costs, delay: 60))
        XCTAssertEqual(drop.edits.count, 1)
        guard case .drop(let id) = drop.edits.first else { return XCTFail("Expected a single drop") }
        XCTAssertEqual(id, optional.id)
    }

    private func suggestion(_ frame: PlanningFrame) async throws -> PlanFix {
        let result = try await FeasibilitySolver().solve(frame)
        guard case .suggestion(let fix) = result else {
            XCTFail("Expected verified suggestion, received \(result)")
            throw NavigationFailure.noRoute
        }
        XCTAssertEqual(fix.baseRevision, frame.revision)
        return fix
    }
}
