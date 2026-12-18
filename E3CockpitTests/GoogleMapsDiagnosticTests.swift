import Synchronization
import XCTest
@testable import E3Cockpit

@MainActor
final class GoogleMapsDiagnosticTests: XCTestCase {
    func testTemporaryAppleFallbackDoesNotOverwriteSavedProvider() {
        let suite = KeychainCredentialStore(service: "com.e3cockpit.test.\(UUID().uuidString)")
        let state = MapsState(store: suite, isShared: false)
        state.provider = .google
        XCTAssertTrue(state.save("AIzaTestKey12345", provideKey: { _ in true }))
        XCTAssertTrue(state.usesGoogle)

        state.temporaryAppleFallback = true
        XCTAssertFalse(state.usesGoogle)
        XCTAssertEqual(state.provider, .google)

        state.temporaryAppleFallback = false
        XCTAssertTrue(state.usesGoogle)
    }

    func testGoogleTripSearchWorksWithoutOriginAndRequestsMultipleResults() async throws {
        let capturedData = Mutex<Data?>(nil)
        let json = """
        {
          "places": [
            {
              "id": "p1",
              "displayName": { "text": "Zachry Engineering" },
              "formattedAddress": "125 Spence St, College Station, TX",
              "location": { "latitude": 30.6213, "longitude": -96.3404 }
            }
          ]
        }
        """.data(using: .utf8)!

        let client = GoogleTripClient(key: "AIzaTestKey12345") { request in
            capturedData.withLock { $0 = request.httpBody }
            return (json, 200)
        }
        let stops = try await client.search("Zachry", near: nil, food: false)
        let bodyData = try XCTUnwrap(capturedData.withLock { $0 })
        let capturedBody = try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
        XCTAssertEqual(stops.count, 1)
        XCTAssertEqual(stops[0].subtitle, "125 Spence St, College Station, TX")
        XCTAssertEqual(capturedBody?["pageSize"] as? Int, 10)
        XCTAssertNil(capturedBody?["locationBias"])
    }

    func testDiagnosticsExportRedactsCredentials() {
        BLEDiagnosticStore.shared.clear()
        BLEDiagnosticStore.shared.record(category: "BLE", message: "Connected to scooter")
        let report = BLEDiagnosticStore.shared.exportText(
            appVersion: "1.2.4",
            build: "12",
            mapSummary: "provider=google",
            gpsSummary: "Active fix",
            speechSummary: "On"
        )
        XCTAssertTrue(report.contains("Segway + Diagnostics (Redacted)"))
        XCTAssertTrue(report.contains("1.2.4 (12)"))
        XCTAssertFalse(report.contains("AIza"))
    }
}
