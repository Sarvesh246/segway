import XCTest
import Synchronization
@testable import E3Cockpit

private final class RouterQuotaStore: QuotaPersisting, @unchecked Sendable {
    var data: Data?
    func load() -> Data? { data }
    func save(_ data: Data) { self.data = data }
}

private struct StubWeather: WeatherProviding {
    func weather(at point: GeoCoordinate) async throws -> WeatherWindow {
        WeatherWindow(current: .unavailable(reason: "stub"), hourly: [])
    }
}

private struct StubElevation: ElevationProviding {
    func profile(polyline: [GeoCoordinate]) async throws -> [Station] {
        [Station(point: polyline[0], alongMeters: 0, height: .unavailable(reason: "stub"))]
    }
}

private struct StubEnergyPredictor: EnergyPredicting {
    func predict(_ trace: RideTrace, inputs: EnergyInputs, learning: (any EnergyLearning)?) -> EnergyReport {
        let meters = trace.meters.value ?? 1000
        let sec = trace.bicycleSeconds.value ?? 100
        let wh = meters * 0.01
        let cost = ModeCost(
            mode: .drive,
            seconds: .estimated(sec, confidence: 0, sampleCount: 0),
            wh: .estimated(wh, confidence: 0, sampleCount: 0),
            batteryPoints: .estimated(wh / 3.4, confidence: 0, sampleCount: 0),
            remainingPercent: .estimated(80 - wh / 3.4, confidence: 0, sampleCount: 0)
        )
        return EnergyReport(
            selected: .estimated(cost, confidence: 0, sampleCount: 0),
            alternatives: [],
            coaching: .unavailable(reason: "none"),
            steep: .estimated([], confidence: 0, sampleCount: 0)
        )
    }
}

final class ScooterRouterTests: XCTestCase {
    func testPolylinePrecisionAndInvalidByte() throws {
        let points = try XCTUnwrap(PolylineCodec.decode("_p~iF~ps|U_ulLnnqC_mqNvxq`@"))
        XCTAssertEqual(points, [.init(latitude: 38.5, longitude: -120.2),
                                .init(latitude: 40.7, longitude: -120.95),
                                .init(latitude: 43.252, longitude: -126.453)])
        XCTAssertNil(PolylineCodec.decode("_p~iF~ps|U_ulLnnqC\u{7F}???"))
    }

    func testEssentialsMaskWalkLegAndRanking() async throws {
        let seenModes = Mutex<[String]>([])
        let gate = NavigationQuotaGate(
            budgets: [.googleRoutes: GoogleServiceBudget(dailyCap: 100, monthlyCap: 1000)],
            store: RouterQuotaStore()
        ) { req in
            XCTAssertEqual(req.value(forHTTPHeaderField: "X-Goog-FieldMask"), ScooterRouterCodecs.fieldMask)
            let body = try JSONSerialization.jsonObject(with: try XCTUnwrap(req.httpBody)) as? [String: Any]
            XCTAssertNil(body?["routingPreference"])
            let mode = try XCTUnwrap(body?["travelMode"] as? String)
            seenModes.withLock { $0.append(mode) }
            if mode == "BICYCLE" {
                return NavigationHTTPResponse(data: Data(#"""
                {"routes":[
                  {"duration":"120s","distanceMeters":600,"polyline":{"encodedPolyline":"_p~iF~ps|U_ulLnnqC"},"legs":[{"steps":[{"navigationInstruction":{"instructions":"Go","maneuver":"TURN_LEFT"},"distanceMeters":600,"staticDuration":"120s"}]}]},
                  {"duration":"150s","distanceMeters":450,"polyline":{"encodedPolyline":"_p~iF~ps|U_mqNvxq`@"},"legs":[{"steps":[]}]}
                ]}
                """#.utf8), statusCode: 200, headers: [:])
            }
            return NavigationHTTPResponse(data: Data(#"""
            {"routes":[{"duration":"45s","distanceMeters":50,"polyline":{"encodedPolyline":"_p~iF~ps|U_ulLnnqC"},"legs":[{"steps":[]}]}]}
            """#.utf8), statusCode: 200, headers: [:])
        }

        let router = ScooterRouter(
            googleAPIKey: "gkey", quotaGate: gate,
            weatherProvider: StubWeather(), elevationProvider: StubElevation(), energyPredictor: StubEnergyPredictor()
        )
        let query = RouteQuery(
            origin: GeoCoordinate(latitude: 30.61, longitude: -96.34),
            entrance: GeoCoordinate(latitude: 30.621, longitude: -96.351),
            rack: RackTarget(id: "r1", coordinate: GeoCoordinate(latitude: 30.62, longitude: -96.35)),
            departure: Date(),
            energy: EnergyInputs(
                mode: .measured(.drive, at: Date()),
                recovery: .measured(.medium, at: Date()),
                massKg: .estimated(85, confidence: 0, sampleCount: 0),
                usableWh: .estimated(340, confidence: 0, sampleCount: 0),
                chargePercent: .measured(80, at: Date()),
                reservePercent: .estimated(15, confidence: 0, sampleCount: 0),
                rates: EnergyBaselines()
            )
        )

        let choices = try await router.choices(for: query)
        XCTAssertEqual(seenModes.withLock { $0 }, ["BICYCLE", "WALK"])
        XCTAssertEqual(choices.count, 2)
        XCTAssertTrue(choices[0].ranks.contains(.fastest))
        XCTAssertEqual(choices[0].totalSeconds.value, 165)
        XCTAssertTrue(choices[1].ranks.contains(.shortest))
        XCTAssertTrue(choices[1].ranks.contains(.mostEnergyEfficient))
    }

    func testMissingKeyFailsWithoutNetwork() async {
        let gate = NavigationQuotaGate(budgets: [:], store: RouterQuotaStore()) { _ in
            XCTFail("Unexpected network call")
            return NavigationHTTPResponse(data: Data(), statusCode: 500, headers: [:])
        }
        let router = ScooterRouter(
            googleAPIKey: "", quotaGate: gate,
            weatherProvider: StubWeather(), elevationProvider: StubElevation(), energyPredictor: StubEnergyPredictor()
        )
        let query = RouteQuery(
            origin: GeoCoordinate(latitude: 30.61, longitude: -96.34),
            entrance: GeoCoordinate(latitude: 30.62, longitude: -96.35),
            rack: RackTarget(id: "r1", coordinate: GeoCoordinate(latitude: 30.62, longitude: -96.35)),
            departure: Date(),
            energy: EnergyInputs(
                mode: .measured(.drive, at: Date()),
                recovery: .unavailable(reason: "none"),
                massKg: .estimated(85, confidence: 0, sampleCount: 0),
                usableWh: .estimated(340, confidence: 0, sampleCount: 0),
                chargePercent: .unavailable(reason: "none"),
                reservePercent: .estimated(15, confidence: 0, sampleCount: 0),
                rates: EnergyBaselines()
            )
        )
        do {
            _ = try await router.choices(for: query)
            XCTFail("Expected missingKey")
        } catch let err as NavigationFailure {
            XCTAssertEqual(err, .missingKey)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
