import XCTest
@testable import E3Cockpit

@MainActor
final class ReachabilityEngineTests: XCTestCase {
    private typealias F = Phase5Fixture
    private let a = F.origin
    private let b = GeoCoordinate(latitude: 30.612, longitude: -96.341)

    func testDirectedMidEdgeTurnAndNoImpliedReverse() async throws {
        let forward = F.arc(1, 0, 1, [a, b], wh: 6, reverse: 2)
        let reverse = F.arc(2, 1, 0, [b, a], wh: 9, reverse: 1, samples: 4)
        let frame = F.frame(costs: F(graph: [forward, reverse]), charge: 20)
        let engine = ReachabilityEngine()
        let one = try await engine.bands(frame, mode: .oneWay)
        let round = try await engine.bands(frame, mode: .roundTrip)
        let oneSpan = try XCTUnwrap(one.realistic.spans.value?.first)
        let roundSpan = try XCTUnwrap(round.realistic.spans.value?.first)
        XCTAssertEqual(oneSpan.fraction, 0...1)
        XCTAssertEqual(roundSpan.fraction.upperBound, 2.0 / 3.0, accuracy: 1e-12)
        XCTAssertEqual(roundSpan.samples, 4)

        let disconnected = F.frame(costs: F(graph: [F.arc(1, 0, 1, [a, b], wh: 6)]), charge: 20)
        let noTurn = try await engine.bands(disconnected, mode: .roundTrip)
        XCTAssertEqual(noTurn.realistic.spans.value?.count, 0)
        XCTAssertEqual(noTurn.realistic.maximumDistanceMiles.value, 0)
    }

    func testAlternateDirectedReturnAndRiskBands() async throws {
        let c = GeoCoordinate(latitude: 30.6125, longitude: -96.341)
        let cycle = [F.arc(1, 0, 1, [a, b], wh: 6),
                     F.arc(2, 1, 2, [b, c], wh: 1), F.arc(3, 2, 0, [c, a], wh: 2)]
        let result = try await ReachabilityEngine().bands(F.frame(costs: F(graph: cycle), charge: 20),
                                                         mode: .roundTrip)
        XCTAssertEqual(result.realistic.spans.value?.count, 3)
        XCTAssertTrue(result.realistic.spans.value?.allSatisfy { $0.fraction == 0...1 } == true)
        let risk = F.frame(costs: F(graph: [F.arc(1, 0, 1, [a, b], wh: 8, sigma: 2)]), charge: 17)
        let bands = try await ReachabilityEngine().bands(risk, mode: .oneWay)
        XCTAssertEqual(try XCTUnwrap(bands.conservative.spans.value?.first).fraction.upperBound, 7.0 / 11,
                       accuracy: 1e-12)
        XCTAssertEqual(bands.realistic.spans.value?.first?.fraction, 0...0.875)
        XCTAssertEqual(bands.optimistic.spans.value?.first?.fraction, 0...1)
    }

    func testWitnessSwitchUsesEachReturnPathSampleFloor() async throws {
        let c = GeoCoordinate(latitude: 30.6125, longitude: -96.341)
        let graph = [F.arc(1, 0, 1, [a, b], wh: 6, reverse: 2),
                     F.arc(2, 1, 0, [b, a], wh: 9, reverse: 1, samples: 4),
                     F.arc(3, 1, 2, [b, c], wh: 1, samples: 1),
                     F.arc(4, 2, 0, [c, a], wh: 2)]
        let result = try await ReachabilityEngine().bands(F.frame(costs: F(graph: graph), charge: 20),
                                                         mode: .roundTrip)
        let pieces = try XCTUnwrap(result.realistic.spans.value).filter { $0.arcID == 1 }
        XCTAssertEqual(pieces.map { $0.fraction }, [0...0.6, 0.6...1])
        XCTAssertEqual(pieces.map { $0.samples }, [4, 1])
    }

    func testRiskBandsStayNestedAcrossDeterministicDirectedGraphs() async throws {
        var seed: UInt64 = 341
        func next(_ limit: Int) -> Int {
            seed = 6_364_136_223_846_793_005 &* seed &+ 1
            return Int((seed >> 32) % UInt64(limit))
        }
        let points = (0..<8).map { index in
            GeoCoordinate(latitude: a.latitude + Double(index / 4) * 0.00019,
                          longitude: a.longitude + Double(index % 4) * 0.00021)
        }
        for _ in 0..<20 {
            let graph = (0..<24).compactMap { index -> PathArc? in
                let u = next(points.count)
                let v = next(points.count)
                return u == v ? nil : F.arc(index, u, v, [points[u], points[v]], wh: Double(next(12)),
                                            sigma: Double(next(4)), samples: next(6))
            }
            let frame = F.frame(costs: F(graph: graph), charge: 15 + Double(next(15)))
            for mode in [ReachMode.oneWay, .roundTrip] {
                // The engine checks cell inclusion before returning either shape.
                let bands = try await ReachabilityEngine().bands(frame, mode: mode)
                for (inner, outer) in [(bands.conservative, bands.realistic), (bands.realistic, bands.optimistic)] {
                    let innerSpans = try XCTUnwrap(inner.spans.value)
                    let outerSpans = try XCTUnwrap(outer.spans.value)
                    for span in innerSpans {
                        let matching = outerSpans.filter { $0.arcID == span.arcID }
                        let lo = try XCTUnwrap(matching.map { $0.fraction.lowerBound }.min())
                        let hi = try XCTUnwrap(matching.map { $0.fraction.upperBound }.max())
                        XCTAssertLessThanOrEqual(lo, span.fraction.lowerBound)
                        XCTAssertGreaterThanOrEqual(hi, span.fraction.upperBound)
                    }
                }
            }
        }
    }

    func testMinimumReserveAndMissingEvidence() async throws {
        let frame = F.frame(capacity: 300)
        let engine = ReachabilityEngine()
        let regular = try await engine.bands(frame, mode: .oneWay)
        let minimum = try await engine.bands(frame, mode: .reserve, minimumReserve: F.estimate(25))
        let missing = try await engine.bands(frame, mode: .reserve)
        XCTAssertEqual(try XCTUnwrap(regular.realistic.budgetWh.value), 120, accuracy: 1e-12)
        XCTAssertEqual(minimum.realistic.budgetWh.value, 75)
        XCTAssertNil(missing.realistic.budgetWh.value)
        XCTAssertNil(missing.realistic.maximumDistanceMiles.value)
    }

    func testGridKeepsHolesAndSeparatesDiagonalContact() throws {
        var grid = GridPolygonizer()
        let ring = [(200_002, 1_600_002), (200_012, 1_600_002),
                    (200_012, 1_600_012), (200_002, 1_600_012), (200_002, 1_600_002)]
        for (a, b) in zip(ring, ring.dropFirst()) {
            try grid.mark(UTM14Grid.coordinate(x: a.0, y: a.1), UTM14Grid.coordinate(x: b.0, y: b.1),
                          from: 0, to: 1)
        }
        let polygons = try grid.polygons()
        XCTAssertEqual(polygons.count, 1)
        XCTAssertEqual(polygons.first?.holes.count, 1)
        XCTAssertEqual(polygons.first?.shell.first, polygons.first?.shell.last)

        let diagonal = GridPolygonizer(cells: [GridCell(x: 0, y: 0), GridCell(x: 1, y: 1)])
        XCTAssertEqual(try diagonal.polygons().count, 2)
    }

    func testMissingCostsClipAndZeroCostCyclesTerminate() async throws {
        let missing = PathArc(id: 1, tail: 0, head: 1, reverseID: nil, points: [a, b],
                              meters: F.estimate(100), seconds: F.estimate(10),
                              meanWh: .unavailable(reason: "Missing DEM"), sigmaWh: F.estimate(2), samples: 0)
        let unknown = try await ReachabilityEngine().bands(F.frame(costs: F(graph: [missing])), mode: .oneWay)
        XCTAssertTrue(unknown.realistic.clipped)
        XCTAssertNil(unknown.realistic.maximumDistanceMiles.value)
        let graph = [F.arc(1, 0, 1, [a, b], wh: 0, samples: 0), F.arc(2, 1, 0, [b, a], wh: 0)]
        let zero = try await ReachabilityEngine().bands(F.frame(costs: F(graph: graph)), mode: .roundTrip)
        XCTAssertEqual(zero.realistic.spans.value?.count, 2)
        XCTAssertEqual(zero.realistic.spans.value?.first?.samples, 0)
    }
}

