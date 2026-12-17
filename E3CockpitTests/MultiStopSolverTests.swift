import XCTest
@testable import E3Cockpit

@MainActor
final class MultiStopSolverTests: XCTestCase {
    private typealias F = Phase5Fixture

    func testGoogleDetourPlacesFieldMaskExcludesEnterpriseFields() async throws {
        final class MaskBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _value: String?
            var value: String? {
                get { lock.withLock { _value } }
                set { lock.withLock { _value = newValue } }
            }
        }
        let capturedMask = MaskBox()
        let payload = """
        {"places":[{"id":"p1","displayName":{"text":"Quad Coffee"},"location":{"latitude":30.615,"longitude":-96.342},"types":["coffee_shop"]}]}
        """.data(using: .utf8)!
        let client = GoogleDetourPlacesClient(key: "test-key") { request in
            capturedMask.value = request.value(forHTTPHeaderField: "X-Goog-FieldMask")
            return NavigationHTTPResponse(data: payload, statusCode: 200, headers: [:])
        }
        _ = try await client.search(query: DetourQuery(category: .coffee), near: F.origin)
        let fields = Set((capturedMask.value ?? "").split(separator: ",").map(String.init))
        XCTAssertEqual(fields, ["places.id", "places.displayName", "places.location", "places.types"])
        for enterprise in ["rating", "userRatingCount", "regularOpeningHours", "priceLevel", "nationalPhoneNumber", "websiteUri"] {
            XCTAssertFalse(fields.contains(enterprise), "Unexpected enterprise field: \(enterprise)")
        }
    }

    func testFixedTwoPMClassAndTwoErrandsLatestDeparture() async throws {
        let errand1 = F.stop("Mail", dwell: 120)
        let errand2 = F.stop("Print", dwell: 180)
        let class2PM = F.stop("Class 2PM", due: 3_600, dwell: 3_000)
        let rules: [UUID: VisitRule] = [
            errand1.id: F.rule(errand1, prep: 60, lock: 30),
            errand2.id: F.rule(errand2, prep: 0, lock: 20),
            class2PM.id: F.rule(class2PM, prep: 30, lock: 30)
        ]
        let costs = F(path: { _, stop, _ in
            switch stop.id {
            case errand1.id: F.access(stop, ride: 180, walk: 45, back: 30, wh: 8)
            case errand2.id: F.access(stop, ride: 240, walk: 40, back: 25, wh: 10)
            default: F.access(stop, ride: 300, walk: 60, back: 0, wh: 12)
            }
        })
        let eval = try await MultiStopPlanner().evaluate(F.frame([errand1, errand2, class2PM], rules: rules, costs: costs))
        XCTAssertEqual(eval.latestStartByStop[class2PM.id]?.value, F.now.addingTimeInterval(3_600 - 420))
        // Class approach (420) + Errand2 (25+180+300=505) + Errand1 (30+120+315=465) = 1390s
        XCTAssertEqual(eval.latestDeparture?.value, F.now.addingTimeInterval(3_600 - 1_390))
        XCTAssertEqual(eval.latestWheelRoll?.value, F.now.addingTimeInterval(3_600 - 1_390 + 60))
        XCTAssertEqual(eval.feasibility.status, .feasible)
    }

    func testFlexibleReorderingKeepsFixedDeadlineImmovable() async throws {
        let flexA = F.stop("Errand A", dwell: 60)
        let flexB = F.stop("Errand B", dwell: 60)
        let fixed = F.stop("Class", due: 2_000, dwell: 600)
        let flexC = F.stop("Errand C", dwell: 60)
        let stops = [flexA, flexB, fixed, flexC]
        let rules = Dictionary(uniqueKeysWithValues: stops.map { ($0.id, F.rule($0)) })
        let costs = F(path: { prev, stop, _ in
            let expensive = (prev == nil && stop.id == flexA.id) || (prev?.id == flexB.id.uuidString && stop.id == fixed.id)
            return F.access(stop, ride: expensive ? 300 : 60, wh: expensive ? 18 : 4)
        })
        XCTAssertFalse(FlexibleOrders(stops).allows([flexC, flexB, fixed, flexA]))
        let optimized = try await MultiStopPlanner().optimize(F.frame(stops, rules: rules, costs: costs))
        XCTAssertEqual(optimized.plan.visits.map(\.id), [flexB.id, flexA.id, fixed.id, flexC.id])
        XCTAssertEqual(optimized.plan.totalEnergyWh.value ?? -1, 16, accuracy: 0.01)
        XCTAssertEqual(optimized.finish.value, F.now.addingTimeInterval(1_020))
    }

    func testTenMinuteDelayCascadesDownstreamETAsAndLatestDeparture() async throws {
        let s1 = F.stop("Stop 1", dwell: 120)
        let s2 = F.stop("Stop 2", dwell: 120)
        let s3 = F.stop("Class", due: 1_200, dwell: 300)
        let costs = F(path: { _, stop, _ in F.access(stop, ride: 120, walk: 30, back: 30, wh: 5) })
        let baseRules = [s1.id: F.rule(s1), s2.id: F.rule(s2), s3.id: F.rule(s3)]
        let base = try await MultiStopPlanner().evaluate(F.frame([s1, s2, s3], rules: baseRules, costs: costs))
        XCTAssertEqual(base.feasibility.status, .feasible)

        // 10-minute (600s) delay at Stop 1 via occupiedUntil pushes Stop 1 departure from +270s to +870s.
        let delayedRules = [s1.id: F.rule(s1, occupied: 870), s2.id: F.rule(s2), s3.id: F.rule(s3)]
        let delayed = try await MultiStopPlanner().evaluate(F.frame([s1, s2, s3], rules: delayedRules, costs: costs))
        XCTAssertEqual(delayed.plan.visits[1].arrival.value?.timeIntervalSince(base.plan.visits[1].arrival.value!), 600)
        XCTAssertEqual(delayed.plan.visits[2].arrival.value?.timeIntervalSince(base.plan.visits[2].arrival.value!), 600)
        XCTAssertTrue(delayed.occupiedConflict)
        XCTAssertNil(delayed.latestDeparture?.value)
        XCTAssertEqual(delayed.feasibility.status, .infeasible)

        let resumed = try await MultiStopPlanner().resume(
            ProgressAnchor(revision: delayed.revision, completed: [delayed.plan.visits[0]],
                           remaining: F.frame([s2, s3], rules: [s2.id: F.rule(s2), s3.id: F.rule(s3)], costs: costs, delay: 900))
        )
        XCTAssertEqual(resumed.latestDeparture?.value, F.now.addingTimeInterval(1_200 - 450))
        XCTAssertEqual(resumed.feasibility.affectedConstraints, [.deadline(stopID: s3.id)])
    }

    func testFeasibilitySolverTriggersAllSevenTiersInPriorityOrder() async throws {
        // 1. Leave earlier (7-min = 420s deadline breach)
        let dueStop = F.stop("Class", due: 780)
        let r1 = F(path: { _, s, _ in F.access(s, ride: 600, wh: 10) })
        let fix1 = try await solveFix(F.frame([dueStop], rules: [dueStop.id: F.rule(dueStop)], costs: r1, delay: 600, mode: .eco))
        guard case .leaveEarlier(let earlier) = fix1.edits.first else { return XCTFail("Expected tier 1 leaveEarlier") }
        XCTAssertEqual(earlier.value, F.now.addingTimeInterval(180))

        // 2. Mode switch (16% return SoC vs 25% floor in Sport -> Drive)
        let socStop = F.stop("Hill")
        let r2 = F(path: { _, s, m in F.access(s, ride: 120, wh: m == .sport ? 34 : 20) })
        let fix2 = try await solveFix(F.frame([socStop], rules: [socStop.id: F.rule(socStop)], costs: r2, charge: 50, reserve: 25, mode: .sport))
        guard case .mode(.drive) = fix2.edits.first else { return XCTFail("Expected tier 2 mode(.drive)") }

        // 3. Reorder flexible stops (Eco, 16% SoC -> 30% SoC)
        let a = F.stop("A"), b = F.stop("B")
        let r3 = F(path: { prev, s, _ in F.access(s, ride: 60, wh: (prev == nil && s.id == a.id) ? 24 : 10) })
        let fix3 = try await solveFix(F.frame([a, b], rules: [a.id: F.rule(a), b.id: F.rule(b)], costs: r3, charge: 50, reserve: 25, mode: .eco))
        guard case .order(let order) = fix3.edits.first else { return XCTFail("Expected tier 3 order") }
        XCTAssertEqual(order, [b.id, a.id])

        // 4. Trim dwell (7-min = 420s deadline breach, delay 0)
        let errand = F.stop("Errand", dwell: 600), fixed = F.stop("Class", due: 300)
        let fix4 = try await solveFix(F.frame([errand, fixed], rules: [errand.id: F.rule(errand, minimum: 120), fixed.id: F.rule(fixed)], mode: .eco))
        guard case .dwell(let id4, let dwell) = fix4.edits.first, id4 == errand.id else { return XCTFail("Expected tier 4 dwell") }
        XCTAssertEqual(dwell.value, 180)

        // 5. Substitute venue (16% SoC -> 35% SoC)
        let far = F.stop("Far")
        var near = F.stop("Near")
        near.coordinate.longitude += 0.002
        let nearCoord = near.coordinate
        let r5 = F(path: { _, s, _ in F.access(s, ride: 60, wh: s.coordinate == nearCoord ? 15 : 34, meters: s.coordinate == nearCoord ? 50 : 100) })
        let fix5 = try await solveFix(F.frame([far], rules: [far.id: F.rule(far, substitutes: [near])], costs: r5, charge: 50, reserve: 25, mode: .eco))
        guard case .venue(let id5, let rep) = fix5.edits.first, id5 == far.id else { return XCTFail("Expected tier 5 venue") }
        XCTAssertEqual(rep.coordinate, nearCoord)

        // 6. Pre-charge (16% return SoC vs 25% floor -> +9 Wh at 60 W = 540s)
        let supply = ChargeSupply(availableFrom: F.estimate(F.now), availableUntil: F.estimate(F.now.addingTimeInterval(1_200)),
                                  netWatts: F.estimate(60), ceilingPercent: F.estimate(80))
        let r6 = F(path: { _, s, _ in F.access(s, ride: 60, wh: 34) })
        let fix6 = try await solveFix(F.frame([socStop], rules: [socStop.id: F.rule(socStop)], costs: r6, delay: 600, charge: 50, reserve: 25, mode: .eco, supply: supply))
        guard case .precharge(let window) = fix6.edits.first else { return XCTFail("Expected tier 6 precharge") }
        XCTAssertEqual(window.addedWh.value ?? -1, 9, accuracy: 0.01)

        // 7. Drop optional stop (16% return SoC vs 25% floor)
        let opt = F.stop("Optional"), req = F.stop("Required")
        let r7 = F(path: { _, s, _ in F.access(s, ride: 60, wh: 17) })
        let fix7 = try await solveFix(F.frame([opt, req], rules: [opt.id: F.rule(opt, priority: 1), req.id: F.rule(req)], costs: r7, charge: 50, reserve: 25, mode: .eco))
        guard case .drop(let dropped) = fix7.edits.first else { return XCTFail("Expected tier 7 drop") }
        XCTAssertEqual(dropped, opt.id)
    }

    func testDetourEngineRejectsTimeOrEnergySlackViolations() async throws {
        struct StubPlaces: DetourPlacesProviding {
            let places: [DetourPlace]
            func search(query: DetourQuery, near center: GeoCoordinate) async throws -> [DetourPlace] { places }
        }
        let classStop = F.stop("Class", due: 1_000)
        let costs = F(path: { _, stop, _ in
            switch stop.title {
            case "Good": F.access(stop, ride: 100, wh: 8)
            case "TooSlow": F.access(stop, ride: 350, wh: 5)
            case "TooHungry": F.access(stop, ride: 80, wh: 20)
            default: F.access(stop, ride: 600, wh: 25)
            }
        })
        // T_slack = 1000 - 600 = 400s; E_slack = (50 - 10) - 25 = 15 Wh
        let frame = F.frame([classStop], rules: [classStop.id: F.rule(classStop)], costs: costs, charge: 50, reserve: 10)
        let places = [
            DetourPlace(id: "g", name: "Good", coordinate: F.origin, types: ["coffee_shop"]),
            DetourPlace(id: "t", name: "TooSlow", coordinate: F.origin, types: ["coffee_shop"]),
            DetourPlace(id: "e", name: "TooHungry", coordinate: F.origin, types: ["coffee_shop"])
        ]
        let found = try await DetourEngine(places: StubPlaces(places: places))
            .findDetours(in: frame, query: DetourQuery(category: .coffee, dwellDuration: 60))
        XCTAssertEqual(found.map(\.stop.title), ["Good"])
    }

    func testReachabilityPolygonAreasOrderedAndOffline() async throws {
        let p0 = F.origin
        let p1 = GeoCoordinate(latitude: p0.latitude + 0.002, longitude: p0.longitude)
        let p2 = GeoCoordinate(latitude: p0.latitude + 0.002, longitude: p0.longitude + 0.002)
        let p3 = GeoCoordinate(latitude: p0.latitude, longitude: p0.longitude + 0.002)
        let p4 = GeoCoordinate(latitude: p0.latitude + 0.004, longitude: p0.longitude + 0.002)
        let graph = [
            F.arc(1, 0, 1, [p0, p1], wh: 10, sigma: 2, reverse: 2),
            F.arc(2, 1, 0, [p1, p0], wh: 10, sigma: 2, reverse: 1),
            F.arc(3, 1, 2, [p1, p2], wh: 10, sigma: 2, reverse: 4),
            F.arc(4, 2, 1, [p2, p1], wh: 10, sigma: 2, reverse: 3),
            F.arc(5, 0, 3, [p0, p3], wh: 10, sigma: 2, reverse: 6),
            F.arc(6, 3, 0, [p3, p0], wh: 10, sigma: 2, reverse: 5),
            F.arc(7, 2, 4, [p2, p4], wh: 8, sigma: 2, reverse: 8),
            F.arc(8, 4, 2, [p4, p2], wh: 8, sigma: 2, reverse: 7)
        ]
        // Budget = 25 Wh: Conservative (13/13), Realistic (10/10/8), Optimistic (8/8/6)
        let frame = F.frame(costs: F(graph: graph), charge: 35, reserve: 10)
        let engine = ReachabilityEngine()
        let oneWay = try await engine.bands(frame, mode: .oneWay)
        let roundTrip = try await engine.bands(frame, mode: .roundTrip)

        let cArea = totalArea(oneWay.conservative.polygons.value ?? [])
        let rArea = totalArea(oneWay.realistic.polygons.value ?? [])
        let oArea = totalArea(oneWay.optimistic.polygons.value ?? [])
        let rtArea = totalArea(roundTrip.realistic.polygons.value ?? [])
        XCTAssertGreaterThan(cArea, 0)
        XCTAssertLessThan(cArea, rArea)
        XCTAssertLessThan(rArea, oArea)
        XCTAssertLessThan(rtArea, rArea)
    }

    private func solveFix(_ frame: PlanningFrame) async throws -> PlanFix {
        guard case .suggestion(let fix) = try await FeasibilitySolver().solve(frame) else {
            XCTFail("Expected suggestion")
            throw NavigationFailure.noRoute
        }
        return fix
    }

    private func totalArea(_ polygons: [PathPolygon]) -> Double {
        func ringArea(_ ring: [GeoCoordinate]) -> Double {
            guard ring.count >= 3 else { return 0 }
            var sum = 0.0
            for i in 0..<(ring.count - 1) {
                sum += ring[i].longitude * ring[i + 1].latitude - ring[i + 1].longitude * ring[i].latitude
            }
            return abs(sum) * 0.5
        }
        return polygons.reduce(0) { acc, poly in
            acc + ringArea(poly.shell) - poly.holes.reduce(0) { $0 + ringArea($1) }
        }
    }
}
