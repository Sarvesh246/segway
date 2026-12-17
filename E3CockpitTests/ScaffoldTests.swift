import XCTest

final class ScaffoldTests: XCTestCase {
    private func json(_ name: String, _ ext: String, in bundle: Bundle) throws -> [String: Any] {
        let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: ext), "\(name).\(ext) missing")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        return try XCTUnwrap(object as? [String: Any])
    }

    func testBikeRackFixtureIsBundled() throws {
        let racks = try json("tamu_bike_racks", "geojson", in: .main)
        XCTAssertFalse(try XCTUnwrap(racks["features"] as? [Any]).isEmpty)
    }

    func testRegisterMapIsBundled() throws {
        XCTAssertNotNil(try json("e3pro_registers", "json", in: .main)["registers"])
    }

    func testVectorFixtureIsBundled() throws {
        let bundle = Bundle(for: ScaffoldTests.self)
        XCTAssertNotNil(try json("phase0_test_vectors", "json", in: bundle)["vectors"])
    }
}
