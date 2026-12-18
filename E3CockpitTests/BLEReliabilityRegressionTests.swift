import Foundation
import XCTest
@testable import E3Cockpit

@MainActor
final class BLEReliabilityRegressionTests: XCTestCase {
    func testZeroStandbyRegisterWithLiveControllerReportsAwake() async throws {
        let link = BLETestLink()
        link.useSharedCounter = true
        // 0x21:0x4D returns 0 (standby) while controller 0x20:0xB4 returns 97% SoC.
        link.boardPayloads[0x214D] = Data([0x00, 0x00])
        link.boardPayloads[0x20B4] = Data([97, 0x00])
        link.boardPayloads[0x20B5] = Data([0x00, 0x00])
        link.boardPayloads[0x2075] = Data([0x01, 0x00])
        let actor = ScooterBLEActor(link: link, registers: try .bundled())
        try await actor.connect(device: UUID(), pairing: BLETestData.pairing)

        for _ in 0..<80 {
            let sample = await actor.snapshot().3
            if sample.isScooterAwake.live == true && sample.stateOfChargePercent.live == 97 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        let sample = await actor.snapshot().3
        XCTAssertEqual(sample.isScooterAwake.live, true)
        XCTAssertEqual(sample.stateOfChargePercent.live, 97)
        await actor.releaseToSegwayApp()
    }

    func testZeroStandbyRegisterWithSilentControllerConfirmsStandby() async throws {
        let link = BLETestLink()
        link.useSharedCounter = true
        link.boardPayloads[0x214D] = Data([0x00, 0x00])
        link.boardPayloads[0x211C] = Data([0x01, 0x00])
        link.silentBoards = [ScooterBLEConstants.controller, 0x07]
        let actor = ScooterBLEActor(link: link, registers: try .bundled())
        try await actor.connect(device: UUID(), pairing: BLETestData.pairing)

        for _ in 0..<150 {
            let sample = await actor.snapshot().3
            // Standby is published just before the lock register is read back.
            if sample.isScooterAwake.live == false && sample.isLocked.live != nil { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        let sample = await actor.snapshot().3
        XCTAssertEqual(sample.isScooterAwake.live, false)
        XCTAssertEqual(sample.isLocked.live, true)
        await actor.releaseToSegwayApp()
    }

    func testWriteFailedEventDoesNotTearDownReadySession() async throws {
        let link = BLETestLink()
        link.useSharedCounter = true
        let map = try BLETestRegisters.map([("manual", 0x12, 1)])
        let key = BLETestRegisters.key("manual", register: 0x12, length: 1) { $0.first ?? 0 }
        let actor = ScooterBLEActor(link: link, registers: map)
        try await actor.connect(device: UUID(), pairing: BLETestData.pairing)
        let currentSession = await actor.session
        let session = try XCTUnwrap(currentSession)

        link.emit(.writeFailed, for: session)
        try await Task.sleep(for: .milliseconds(20))
        let stillActive = await actor.session
        XCTAssertEqual(stillActive, session)
        let readVal = await actor.read(key)
        XCTAssertEqual(readVal.live, 7)
        await actor.releaseToSegwayApp()
    }

    func testPowerOffDisconnectIsReportedAsSentNotBlocked() async throws {
        let link = BLETestLink()
        link.useSharedCounter = true
        link.boardPayloads[0x214D] = Data([0x01, 0x00])
        link.boardPayloads[0x20B5] = Data([0x00, 0x00])
        let actor = ScooterBLEActor(link: link, registers: try .bundled())
        try await actor.connect(device: UUID(), pairing: BLETestData.pairing)

        for _ in 0..<80 {
            let sample = await actor.snapshot().3
            if sample.speedMPH.live == 0 { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        let currentSession = await actor.session
        let session = try XCTUnwrap(currentSession)
        let task = Task { await actor.powerOffScooter(readbackDelay: .milliseconds(150)) }
        try await Task.sleep(for: .milliseconds(40))
        link.emit(.closed, for: session)
        let outcome = await task.value
        guard case .sent(let message, _) = outcome else {
            return XCTFail("Expected .sent when scooter disconnects after power off, got \(outcome)")
        }
        XCTAssertTrue(message.contains("Power off sent"))
    }

    func testRideModeReadbackMismatchRestoresConfirmedGear() async throws {
        let link = BLETestLink()
        link.useSharedCounter = true
        link.boardPayloads[0x214D] = Data([0x01, 0x00])
        link.boardPayloads[0x20B5] = Data([0x00, 0x00])
        link.boardPayloads[0x2075] = Data([0x01, 0x00]) // Stays in Drive
        let actor = ScooterBLEActor(link: link, registers: try .bundled())
        try await actor.connect(device: UUID(), pairing: BLETestData.pairing)

        for _ in 0..<80 {
            let sample = await actor.snapshot().3
            if sample.speedMPH.live == 0 { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        link.ignoreNextWriteNR = true
        let outcome = await actor.setRideMode(.sport, readbackDelay: .milliseconds(50))
        guard case .readbackMismatch = outcome else {
            return XCTFail("Expected .readbackMismatch when firmware ignores 0x75 write, got \(outcome)")
        }
        let sample = await actor.snapshot().3
        XCTAssertEqual(sample.rideMode.live, .drive)
        await actor.releaseToSegwayApp()
    }

    func testVehicleStateCacheScopesBySerialAndMarksStale() {
        let serialA = Data("N4GSC2601A0001".utf8)
        let serialB = Data("N4GSC2601B0002".utf8)
        var tel = ScooterTelemetry.unavailable(reason: "Test")
        tel.stateOfChargePercent = .measured(82, at: .now)
        tel.isScooterAwake = .measured(true, at: .now)
        tel.isLocked = .measured(false, at: .now)
        VehicleStateCache.save(tel, serial: serialA)

        let restoredA = VehicleStateCache.restoreStaleTelemetry(for: serialA)
        XCTAssertNil(restoredA?.stateOfChargePercent.live)
        XCTAssertEqual(restoredA?.stateOfChargePercent.value, 82)
        XCTAssertEqual(restoredA?.isScooterAwake.value, true)
        XCTAssertNil(VehicleStateCache.restoreStaleTelemetry(for: serialB))
    }
}
