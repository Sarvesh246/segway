import Foundation
import XCTest
@testable import E3Cockpit

final class VehicleAutomationServiceTests: XCTestCase {
    private actor MockExecutor: ScooterCommandExecuting {
        var nextRGBReadback: ScooterTelemetry?
        var nextPresetReadback: ScooterTelemetry?
        private(set) var rgbWriteCount = 0
        private(set) var presetWriteCount = 0

        func setRGBReadback(_ telemetry: ScooterTelemetry?) {
            nextRGBReadback = telemetry
        }

        func setPresetReadback(_ telemetry: ScooterTelemetry?) {
            nextPresetReadback = telemetry
        }

        func writeUnderglow(_ rgb: RGBUnderglow) async -> ScooterTelemetry? {
            rgbWriteCount += 1
            return nextRGBReadback
        }

        func applyPresetAndReadback(_ preset: VehicleAutomationService.Preset) async -> ScooterTelemetry? {
            presetWriteCount += 1
            return nextPresetReadback
        }
    }

    @MainActor
    func testUnknownSpeedAndFailedReadback() async {
        let executor = MockExecutor()
        let service = VehicleAutomationService(executor: executor)
        let ride = CockpitRide()
        ride.data.connected = true
        let color = RGBUnderglow(red: 96, green: 165, blue: 250)
        XCTAssertNil(VehicleAutomationService.targetRGB(for: .batteryGauge, telemetry: ride.data.telemetry, custom: color))
        let blocked = await service.syncDynamicUnderglow(color, ride: ride)
        XCTAssertEqual(blocked, .blockedWhileMoving)
        let time = Date.now
        ride.data.telemetry.speedMPH = .measured(0, at: time)
        let result = await service.syncDynamicUnderglow(color, ride: ride, now: time)
        XCTAssertEqual(result, .pendingHardwareVerification)
        XCTAssertFalse(service.canWriteRGB(color, now: time.addingTimeInterval(29)))
        XCTAssertTrue(service.canWriteRGB(color, now: time.addingTimeInterval(30)))
        let writes = await executor.rgbWriteCount
        XCTAssertEqual(writes, 1)
    }

    @MainActor
    func testRGBRateLimitAndChangeOnlyProtection() async {
        let executor = MockExecutor()
        let service = VehicleAutomationService(executor: executor)
        let ride = CockpitRide()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var telemetry = ScooterTelemetry.unavailable(reason: "Init")
        telemetry.speedMPH = .measured(0, at: t0)
        let blue = RGBUnderglow(red: 96, green: 165, blue: 250)
        telemetry.underglow = .measured(blue, at: t0)
        ride.data.connected = true
        ride.data.telemetry = telemetry

        await executor.setRGBReadback(telemetry)

        let first = await service.syncDynamicUnderglow(blue, ride: ride, now: t0)
        XCTAssertEqual(first, .written(blue, at: t0))

        // Identical color is skipped even after cooldown.
        let unchanged = await service.syncDynamicUnderglow(blue, ride: ride, now: t0.addingTimeInterval(40))
        XCTAssertEqual(unchanged, .skippedUnchanged)

        // Different color within 30s is skipped.
        let green = RGBUnderglow(red: 52, green: 211, blue: 153)
        let cooldown = await service.syncDynamicUnderglow(green, ride: ride, now: t0.addingTimeInterval(15))
        if case .skippedCooldown(let remaining) = cooldown {
            XCTAssertEqual(remaining, 15, accuracy: 0.1)
        } else {
            XCTFail("Expected cooldown skip")
        }

        let writes = await executor.rgbWriteCount
        XCTAssertEqual(writes, 1)
    }

    @MainActor
    func testPresetNeverFabricatesMeasuredTelemetryWithoutReadback() async {
        let service = VehicleAutomationService(executor: nil)
        let ride = CockpitRide()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        ride.data.connected = true
        ride.data.telemetry.speedMPH = .measured(0, at: t0)
        ride.data.telemetry.rideMode = .unavailable(reason: "Unconfirmed")

        let outcome = await service.applyPreset(.campus, ride: ride, now: t0)
        XCTAssertEqual(outcome, .pendingHardwareVerification(.campus))
        XCTAssertNil(ride.data.telemetry.rideMode.live)
    }

    @MainActor
    func testPresetVerifiesAuthenticatedReadback() async {
        let executor = MockExecutor()
        let service = VehicleAutomationService(executor: executor)
        let ride = CockpitRide()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        ride.data.connected = true
        ride.data.telemetry.speedMPH = .measured(0, at: t0)

        var readback = ScooterTelemetry.unavailable(reason: "Init")
        readback.speedMPH = .measured(0, at: t0)
        readback.rideMode = .measured(.drive, at: t0)
        await executor.setPresetReadback(readback)

        let outcome = await service.applyPreset(.campus, ride: ride, now: t0)
        XCTAssertEqual(outcome, .verified(.campus, at: t0))
        XCTAssertEqual(ride.data.telemetry.rideMode.live, .drive)
    }
}
