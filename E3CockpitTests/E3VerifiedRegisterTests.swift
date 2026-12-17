import Foundation
import XCTest
@testable import E3Cockpit

final class E3VerifiedRegisterTests: XCTestCase {
    func testBundledRegisterMapDecodesVerifiedHardwareRegisters() throws {
        let map = try RegisterMap.bundled()
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        func decode<T>(_ key: RegisterKey<T>, _ bytes: [UInt8]) throws -> ProvenancedValue<T> {
            let row = try map.resolve(key)
            return map.decode(key, row: row, payload: Data(bytes), at: now)
        }

        XCTAssertEqual(try decode(.tailLightMode, [0x00, 0x00]).live, .flashing)
        XCTAssertEqual(try decode(.tailLightMode, [0x01, 0x00]).live, .alwaysOn)
        XCTAssertNil(try decode(.tailLightMode, [0x02, 0x00]).live)

        XCTAssertEqual(try decode(.guardModeEnabled, [0x00, 0x08]).live, false)
        XCTAssertEqual(try decode(.guardModeEnabled, [0x02, 0x08]).live, true)

        XCTAssertEqual(try decode(.ambientEco, [0x01, 0x00]).live, .breathing)
        XCTAssertEqual(try decode(.ambientEco, [0x02, 0x00]).live, .flowing)
        XCTAssertEqual(try decode(.ambientSport, [0x03, 0x00]).live, .rainbow)
        XCTAssertEqual(try decode(.ambientSport, [0x01, 0x00]).live, .breathing)

        XCTAssertEqual(try decode(.mode, [0x01, 0x00]).live, .drive)
        XCTAssertEqual(try decode(.mode, [0x02, 0x00]).live, .sport)
        XCTAssertEqual(try decode(.mode, [0x03, 0x00]).live, .eco)

        XCTAssertEqual(try decode(.cycles, [0x00, 0x00]).live, 0)
        XCTAssertEqual(try decode(.cycles, [0x05, 0x00]).live, 5)

        let controllerTemp = try XCTUnwrap(try decode(.controllerCelsius, [0xC8, 0x00]).live)
        XCTAssertEqual(controllerTemp, 20.0, accuracy: 0.01)

        let batteryTemp = try XCTUnwrap(try decode(.batteryCelsius, [0x13, 0x00, 0x13, 0x00]).live)
        XCTAssertEqual(batteryTemp, 19.0, accuracy: 0.01)
    }

    @MainActor
    func testPollingPopulatesTailLightGuardModeCyclesAndTemperatures() async throws {
        let link = BLETestLink()
        link.useSharedCounter = true
        link.boardPayloads = [
            0x20B5: Data([0x00, 0x00]),
            0x20B4: Data([0x61, 0x00]),
            0x2075: Data([0x03, 0x00]),
            0x078C: Data([0x14, 0x10]),
            0x20B7: Data([0x38, 0x38, 0x00, 0x00]),
            0x208D: Data([0x01, 0x00]),
            0x208A: Data([0x02, 0x00]),
            0x208B: Data([0x03, 0x00]),
            0x208C: Data([0x01, 0x00]),
            0x207A: Data([0x01, 0x00]),
            0x20B2: Data([0x02, 0x08]),
            0x0759: Data([0x00, 0x00]),
            0x203E: Data([0xC8, 0x00]),
            0x0796: Data([0x13, 0x00, 0x13, 0x00]),
            0x07A0: Data([0x19, 0x10, 0x15, 0x10, 0x13, 0x10, 0x15, 0x10, 0x13, 0x10,
                          0x15, 0x10, 0x13, 0x10, 0x16, 0x10, 0x12, 0x10, 0x13, 0x10,
                          0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        ]
        let suite = "E3VerifiedRegisterTests.\(UUID().uuidString)"
        let actor = ScooterBLEActor(
            link: link,
            registers: try .bundled(),
            ambientCooldown: AmbientCooldownStore(suiteName: suite)
        )
        try await actor.connect(device: UUID(), pairing: BLETestData.pairing)
        for _ in 0..<120 {
            let sample = await actor.snapshot().3
            if sample.batteryTemperatureCelsius.live != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let sample = await actor.snapshot().3
        XCTAssertEqual(sample.rideMode.live, .eco)
        XCTAssertEqual(sample.ambient.eco.live, .flowing)
        XCTAssertEqual(sample.ambient.sport.live, .breathing)
        XCTAssertEqual(sample.tailLightMode.live, .alwaysOn)
        XCTAssertEqual(sample.guardModeEnabled.live, true)
        XCTAssertEqual(sample.chargeCycles.live, 0)
        XCTAssertEqual(sample.controllerTemperatureCelsius.live, 20.0)
        XCTAssertEqual(sample.batteryTemperatureCelsius.live, 19.0)
        await actor.releaseToSegwayApp()
    }
}
