import XCTest
import Synchronization
@testable import E3Cockpit

private final class MemoryQuotaStore: QuotaPersisting, @unchecked Sendable {
    var data: Data?
    func load() -> Data? { data }
    func save(_ data: Data) { self.data = data }
}

private struct WeatherRequests {
    var seenMasks: [String] = []
    var openMeteoCalls = 0
    var failOpenMeteo = false
}

final class WeatherContextClientTests: XCTestCase {
    func testStructuredQuotaDenialFallsBackButGenericDenialDoesNot() async throws {
        for (body, shouldFallback) in [
            (#"{"error":{"status":"RESOURCE_EXHAUSTED"}}"#, true),
            (#"{"error":{"status":"PERMISSION_DENIED"}}"#, false)
        ] {
            let hosts = Mutex<[String]>([])
            let gate = NavigationQuotaGate(
                budgets: [.googleWeather: .init(dailyCap: 5, monthlyCap: 5)],
                store: MemoryQuotaStore()
            ) { request in
                let host = try XCTUnwrap(request.url?.host)
                hosts.withLock { $0.append(host) }
                if host == "api.open-meteo.com" {
                    XCTAssertNil(request.value(forHTTPHeaderField: "X-Goog-FieldMask"))
                    XCTAssertFalse(request.url?.query?.contains("key=") ?? true)
                    return .init(data: Data(), statusCode: 503, headers: [:])
                }
                return .init(data: Data(body.utf8), statusCode: 403, headers: [:])
            }
            let client = WeatherContextClient(googleAPIKey: "gkey", quotaGate: gate)
            _ = try await client.weather(at: .init(latitude: 30.61, longitude: -96.34))
            XCTAssertEqual(hosts.withLock { $0 },
                           shouldFallback ? ["weather.googleapis.com", "api.open-meteo.com"] : ["weather.googleapis.com"])
        }
    }

    func testThrownTransportFailureDoesNotPinCompletedFlight() async throws {
        let calls = Mutex(0)
        let gate = NavigationQuotaGate(store: MemoryQuotaStore()) { _ in
            let count = calls.withLock { $0 += 1; return $0 }
            if count == 1 { throw URLError(.notConnectedToInternet) }
            return .init(data: Data(), statusCode: 200, headers: [:])
        }
        let request = URLRequest(url: try XCTUnwrap(URL(string: "https://api.open-meteo.com/v1/forecast")))
        do {
            _ = try await gate.execute(service: .openMeteo, operation: "forecast",
                                       normalizedInput: "fixture", credentialScope: "keyless") { request }
            XCTFail("Expected offline")
        } catch let error as NavigationFailure {
            XCTAssertEqual(error, .offline)
        }
        let response = try await gate.execute(service: .openMeteo, operation: "forecast",
                                              normalizedInput: "fixture", credentialScope: "keyless") { request }
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(calls.withLock { $0 }, 2)
    }

    func testFieldMasksPaginationPageTwo429AndAgeBoundaries() async throws {
        let clock = Mutex(Date(timeIntervalSince1970: 1_700_000_400))
        let budgets: [QuotaService: GoogleServiceBudget] = [
            .googleWeather: GoogleServiceBudget(dailyCap: 100, monthlyCap: 1000)
        ]
        let requests = Mutex(WeatherRequests())

        let gate = NavigationQuotaGate(budgets: budgets, clock: { clock.withLock { $0 } }, store: MemoryQuotaStore()) { req in
            let url = try XCTUnwrap(req.url)
            if url.host == "weather.googleapis.com" {
                let mask = req.value(forHTTPHeaderField: "X-Goog-FieldMask") ?? ""
                requests.withLock { $0.seenMasks.append(mask) }
                if url.path.contains("currentConditions") {
                    return NavigationHTTPResponse(data: Data(#"""
                    {"currentTime":"2023-11-14T22:20:00Z","temperature":{"degrees":72,"unit":"FAHRENHEIT"},"wind":{"speed":{"value":10,"unit":"MILES_PER_HOUR"},"direction":{"degrees":360}}}
                    """#.utf8), statusCode: 200, headers: [:])
                }
                if url.query?.contains("pageToken=p2") == true {
                    return NavigationHTTPResponse(data: Data(), statusCode: 429, headers: ["Retry-After": "900"])
                }
                return NavigationHTTPResponse(data: Data(#"""
                {"nextPageToken":"p2","forecastHours":[{"interval":{"startTime":"2023-11-14T22:00:00Z","endTime":"2023-11-14T23:00:00Z"},"temperature":{"degrees":70,"unit":"FAHRENHEIT"},"wind":{"speed":{"value":5,"unit":"MILES_PER_HOUR"},"direction":{"degrees":180}}}]}
                """#.utf8), statusCode: 200, headers: [:])
            }
            XCTAssertEqual(url.host, "api.open-meteo.com")
            XCTAssertFalse(url.absoluteString.contains("key="))
            let failOpenMeteo = requests.withLock {
                $0.openMeteoCalls += 1
                return $0.failOpenMeteo
            }
            if failOpenMeteo { return NavigationHTTPResponse(data: Data(), statusCode: 503, headers: [:]) }
            let t0 = Int(floor(clock.withLock { $0 }.timeIntervalSince1970 / 3600) * 3600)
            return NavigationHTTPResponse(data: Data("""
            {"current_units":{"temperature_2m":"°F","wind_speed_10m":"mp/h"},
             "hourly_units":{"temperature_2m":"°F","wind_speed_10m":"mp/h"},
             "current":{"time":\(t0),"temperature_2m":68,"wind_speed_10m":8,"wind_direction_10m":90},
             "hourly":{"time":[\(t0)],"temperature_2m":[68],"wind_speed_10m":[8],"wind_direction_10m":[90]}}
            """.utf8), statusCode: 200, headers: [:])
        }

        let client = WeatherContextClient(googleAPIKey: "gkey", quotaGate: gate, clock: { clock.withLock { $0 } })
        let pt = GeoCoordinate(latitude: 30.61, longitude: -96.34)
        let w1 = try await client.weather(at: pt)
        XCTAssertEqual(w1.current.value?.source, .openMeteo)
        XCTAssertEqual(requests.withLock { $0.openMeteoCalls }, 1)
        XCTAssertEqual(requests.withLock { $0.seenMasks },
                       [WeatherCodecs.currentFieldMask, WeatherCodecs.hourlyFieldMask, WeatherCodecs.hourlyFieldMask])

        clock.withLock { $0 = $0.addingTimeInterval(899) }
        _ = try await client.weather(at: pt)
        XCTAssertEqual(requests.withLock { $0.openMeteoCalls }, 1)

        requests.withLock { $0.failOpenMeteo = true }
        clock.withLock { $0 = $0.addingTimeInterval(1) } // 900s -> stale on failure
        let wStale = try await client.weather(at: pt)
        if case .stale = wStale.current.provenance {} else { XCTFail("Expected stale at 900s") }

        clock.withLock { $0 = $0.addingTimeInterval(2700) } // 3600s -> purged
        let wExpired = try await client.weather(at: pt)
        if case .unavailable = wExpired.current.provenance {} else { XCTFail("Expected unavailable at 3600s") }
    }
}
