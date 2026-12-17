import XCTest
@testable import E3Cockpit

final class GoogleTripClientTests: XCTestCase {
    func testPlaceAndRouteContracts() async throws {
        let origin = GeoCoordinate(latitude: 30, longitude: -96)
        let client = GoogleTripClient(key: "fixture") { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-Api-Key"), "fixture")
            let body = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            if request.url?.host == "places.googleapis.com" {
                XCTAssertEqual(json["includedType"] as? String, "restaurant")
                return (Data(#"""
                {"places":[{"id":"a","displayName":{"text":"Cafe"},"location":{"latitude":30.001,"longitude":-96}}]}
                """#.utf8), 200)
            }
            XCTAssertEqual(request.url?.host, "routes.googleapis.com")
            XCTAssertEqual(json["travelMode"] as? String, "BICYCLE")
            return (Data(#"""
            {"routes":[{"duration":"61.5s","distanceMeters":1609.344,
            "polyline":{"geoJsonLinestring":{"coordinates":[[-96,30],[-96,30.001]]}},
            "legs":[{"steps":[{"navigationInstruction":{"instructions":"Head north"},
            "endLocation":{"latLng":{"latitude":30.001,"longitude":-96}}}]}]}]}
            """#.utf8), 200)
        }
        let results = try await client.search("restaurants", near: origin, food: true)
        let food = try XCTUnwrap(results.first)
        XCTAssertEqual(food.placeID, "a")
        let path = try await client.path(from: origin, to: food.coordinate, walking: false)
        XCTAssertEqual(path.points, [origin, food.coordinate])
        XCTAssertEqual(path.miles, 1, accuracy: 0.0001)
        XCTAssertEqual(path.seconds, 61.5)
        XCTAssertEqual(path.steps.first?.instruction, "Head north")
    }

    func testMissingKeyDoesNotRequestOrInventPlaces() async {
        let client = GoogleTripClient(key: "") { _ in XCTFail("Unexpected network request"); return (Data(), 403) }
        do {
            _ = try await client.search("food", near: .init(latitude: 30, longitude: -96), food: true)
            XCTFail("Missing key must fail")
        } catch { XCTAssertTrue(error.localizedDescription.contains("GOOGLE_MAPS_API_KEY")) }
    }
}
