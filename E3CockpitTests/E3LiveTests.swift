import Foundation
import XCTest
@testable import E3Cockpit

final class E3LiveTests: XCTestCase {
    private struct Samples: Decodable { let readings: [String: String] }

    private func payload(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "phase0_test_vectors", withExtension: "json"))
        let samples = try JSONDecoder().decode(Samples.self, from: Data(contentsOf: url))
        let bytes = Array(try XCTUnwrap(samples.readings[name]).utf8)
        return Data(try stride(from: 0, to: bytes.count, by: 2).map {
            try XCTUnwrap(UInt8(String(decoding: bytes[$0..<($0 + 2)], as: UTF8.self), radix: 16))
        })
    }

    func testParkedReadings() throws {
        let map = try RegisterMap.bundled()
        func value<T: Sendable>(_ key: RegisterKey<T>, _ name: String) throws -> T {
            let row = try map.resolve(key)
            return try XCTUnwrap(map.decode(key, row: row, payload: try payload(name), at: .now).live)
        }
        XCTAssertEqual(try value(.speedMPH, "speed"), 0)
        XCTAssertEqual(try value(.socPercent, "soc"), 97)
        XCTAssertEqual(try value(.voltage, "voltage"), 41.18, accuracy: 0.001)
        XCTAssertEqual(try value(.odometerMiles, "odometer"), 8.94, accuracy: 0.01)
        let cells = try value(.cellsVolts, "cell_group_voltages")
        XCTAssertEqual(cells.count, 10)
        XCTAssertEqual(cells.reduce(0, +), 41.18, accuracy: 0.05)
        XCTAssertEqual(try value(.gear, "ride_mode"), .drive)
        XCTAssertEqual(try value(.gear, "sport"), .sport)
        XCTAssertEqual(try value(.gear, "walk"), .walk)
        XCTAssertEqual(try value(.gear, "eco"), .eco)
        XCTAssertEqual(try value(.ambientEnabled, "ambient_enabled"), true)
        XCTAssertEqual(try value(.ambientEco, "ambient_eco"), .breathing)
        XCTAssertEqual(try value(.ambientDrive, "ambient_drive"), .rainbow)
        XCTAssertEqual(try value(.ambientSport, "ambient_sport"), .rainbow)
        XCTAssertNil(map.decode(RegisterKey<AmbientEffect>.ambientDrive, row: try map.resolve(.ambientDrive),
                                payload: Data([4, 0]), at: .now).live)
        XCTAssertNil(map.decode(RegisterKey<Bool>.ambientEnabled, row: try map.resolve(.ambientEnabled),
                                payload: Data([2, 0]), at: .now).live)
        XCTAssertNil(map.decode(RegisterKey<E3Gear>.gear, row: try map.resolve(.gear),
                                payload: Data([4, 0]), at: .now).live)
        XCTAssertNil(map.decode(RegisterKey<Double>.socPercent, row: try map.resolve(.socPercent),
                                payload: Data([101, 0]), at: .now).live)
    }

    @MainActor func testProductionPollingPublishesAndResets() async throws {
        let link = BLETestLink()
        link.useSharedCounter = true
        link.payloads = try [0xB5: payload("speed"), 0xB4: payload("soc"), 0x75: payload("ride_mode"),
                             0x8C: payload("voltage"), 0xA0: payload("cell_group_voltages")]
        let actor = ScooterBLEActor(link: link, registers: try .bundled())
        try await actor.connect(device: UUID(), pairing: BLETestData.pairing)
        for _ in 0..<100 {
            let sample = await actor.snapshot().3
            if sample.batteryVoltage.live != nil && sample.cellGroupVoltages.live != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let sample = await actor.snapshot().3
        XCTAssertEqual(sample.rideMode.live, .drive)
        XCTAssertEqual(sample.speedMPH.live, 0)
        XCTAssertEqual(sample.stateOfChargePercent.live, 97)
        XCTAssertEqual(sample.cellGroupVoltages.live?.count, 10)
        XCTAssertEqual(Array(link.counters.prefix(5)), [0, 2, 4, 6, 8])
        await actor.releaseToSegwayApp()
        let disconnected = await actor.snapshot().3
        XCTAssertNil(disconnected.speedMPH.live)
    }

    @MainActor func testNotificationCollisionRetriesReadWithFreshCounter() async throws {
        let link = BLETestLink()
        link.useSharedCounter = true
        link.dropNextRead = true
        let map = try BLETestRegisters.map([("manual", 0x12, 1)])
        let key = BLETestRegisters.key("manual", register: 0x12, length: 1) { $0.first ?? 0 }
        let actor = ScooterBLEActor(link: link, registers: map)
        try await actor.connect(device: UUID(), pairing: BLETestData.pairing)
        let result = await actor.read(key)
        XCTAssertEqual(result.live, 7)
        XCTAssertEqual(link.counters, [0, 2, 4, 6])
        await actor.releaseToSegwayApp()
    }
}
