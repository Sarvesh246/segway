import Foundation
import XCTest
@testable import E3Cockpit

final class ScooterTelemetryTests: XCTestCase {
    func testOneReadingDoesNotPopulateOtherTelemetry() throws {
        let date = Date(timeIntervalSince1970: 100)
        var readings = ScooterTelemetry.unavailable(reason: "Disconnected")
        readings.speedMPH = .measured(0, at: date)
        let data = try JSONEncoder().encode(readings)
        let decoded = try JSONDecoder().decode(ScooterTelemetry.self, from: data)

        XCTAssertEqual(decoded, readings)
        XCTAssertEqual(decoded.speedMPH.value, 0)
        XCTAssertNil(decoded.isLocked.value)
        XCTAssertNil(decoded.cellGroupVoltages.value)
    }
}
