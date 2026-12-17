import Foundation
import XCTest
@testable import E3Cockpit

final class DataProvenanceTests: XCTestCase {
    func testRoundTripAndMapPreserveProvenance() throws {
        let date = Date(timeIntervalSince1970: 100)
        let values: [ProvenancedValue<Double>] = [
            .measured(10, at: date), .estimated(11, confidence: 0.5, sampleCount: 4),
            .stale(12, lastMeasured: date), .unavailable(reason: "Disconnected")
        ]
        let data = try JSONEncoder().encode(values)
        let decoded = try JSONDecoder().decode([ProvenancedValue<Double>].self, from: data)

        XCTAssertEqual(decoded, values)
        XCTAssertEqual(decoded.map { $0.map { $0 * 2 }.value }, [20, 22, 24, nil])
        XCTAssertEqual(decoded.map { $0.map { $0 * 2 }.provenance }, values.map(\.provenance))
    }

    func testUnavailablePayloadCannotDecodeWithAValue() throws {
        let missing: ProvenancedValue<Int> = .unavailable(reason: "Disconnected")
        let encoded = try JSONEncoder().encode(missing)
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        document["value"] = 0
        let invalid = try JSONSerialization.data(withJSONObject: document)

        XCTAssertThrowsError(try JSONDecoder().decode(ProvenancedValue<Int>.self, from: invalid))
    }
}
