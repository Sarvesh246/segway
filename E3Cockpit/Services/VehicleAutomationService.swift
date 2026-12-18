import Foundation
import Observation

protocol ScooterCommandExecuting: Sendable {
    func writeUnderglow(_ rgb: RGBUnderglow) async -> ScooterTelemetry?
    func applyPresetAndReadback(_ preset: VehicleAutomationService.Preset) async -> ScooterTelemetry?
}

extension ScooterCommandExecuting {
    func writeUnderglow(_ rgb: RGBUnderglow) async -> ScooterTelemetry? { nil }
}

@MainActor
@Observable
final class VehicleAutomationService {
    enum UnderglowMode: String, CaseIterable, Sendable {
        case batteryGauge = "Battery Gauge · parked"
        case highVisibility = "High-Visibility · night"
        case customStatic = "Custom Static"
    }

    enum Preset: String, CaseIterable, Sendable {
        case campus = "Campus"
        case valet = "Valet"

        var startMPH: Double {
            switch self {
            case .campus: 2.0
            case .valet: 3.0
            }
        }

        var tractionControl: Bool { true }

        var recoveryLevel: String {
            switch self {
            case .campus: "Medium"
            case .valet: "Low"
            }
        }

        var proximityUnlock: Bool { false }

        var expectedRideMode: RideMode {
            switch self {
            case .campus: .drive
            case .valet: .eco
            }
        }
    }

    enum UnderglowWriteOutcome: Equatable, Sendable {
        case written(RGBUnderglow, at: Date)
        case skippedUnchanged
        case skippedCooldown(remainingSeconds: TimeInterval)
        case blockedWhileMoving
        case blockedDisconnected
        case pendingHardwareVerification
    }

    enum PresetOutcome: Equatable, Sendable {
        case verified(Preset, at: Date)
        case pendingHardwareVerification(Preset)
        case blockedWhileMoving
        case blockedDisconnected
        case readbackMismatch(String)
    }

    static let minimumRGBCooldownSeconds: TimeInterval = 30

    var executor: (any ScooterCommandExecuting)?
    private(set) var lastRGBWriteAt: Date?
    private(set) var lastWrittenRGB: RGBUnderglow?
    private(set) var lastUnderglowOutcome: UnderglowWriteOutcome?
    private(set) var lastPresetOutcome: PresetOutcome?
    private(set) var isWritingRGB = false
    private(set) var isApplyingPreset = false

    init(executor: (any ScooterCommandExecuting)? = nil) {
        self.executor = executor
    }

    func canWriteRGB(_ rgb: RGBUnderglow, now: Date = .now) -> Bool {
        if isWritingRGB || lastWrittenRGB == rgb { return false }
        if let lastRGBWriteAt, now.timeIntervalSince(lastRGBWriteAt) < Self.minimumRGBCooldownSeconds {
            return false
        }
        return true
    }

    static func targetRGB(
        for mode: UnderglowMode,
        telemetry: ScooterTelemetry,
        custom: RGBUnderglow
    ) -> RGBUnderglow? {
        switch mode {
        case .customStatic:
            return custom
        case .highVisibility:
            return RGBUnderglow(red: 245, green: 158, blue: 11)
        case .batteryGauge:
            guard let soc = telemetry.stateOfChargePercent.live, (0...100).contains(soc) else { return nil }
            if soc <= 20 { return RGBUnderglow(red: 239, green: 68, blue: 68) }
            if soc <= 50 { return RGBUnderglow(red: 245, green: 158, blue: 11) }
            return RGBUnderglow(red: 52, green: 211, blue: 153)
        }
    }

    @discardableResult
    func syncDynamicUnderglow(
        _ rgb: RGBUnderglow,
        ride: CockpitRide,
        now: Date = .now
    ) async -> UnderglowWriteOutcome {
        guard !ride.data.moving else {
            lastUnderglowOutcome = .blockedWhileMoving
            return .blockedWhileMoving
        }
        guard ride.data.connected else {
            lastUnderglowOutcome = .blockedDisconnected
            return .blockedDisconnected
        }
        guard ride.data.stopped else {
            lastUnderglowOutcome = .blockedWhileMoving
            return .blockedWhileMoving
        }
        if lastWrittenRGB == rgb {
            lastUnderglowOutcome = .skippedUnchanged
            return .skippedUnchanged
        }
        if let lastRGBWriteAt {
            let elapsed = now.timeIntervalSince(lastRGBWriteAt)
            if elapsed < Self.minimumRGBCooldownSeconds {
                let outcome = UnderglowWriteOutcome.skippedCooldown(
                    remainingSeconds: Self.minimumRGBCooldownSeconds - elapsed
                )
                lastUnderglowOutcome = outcome
                return outcome
            }
        }
        guard let executor, !isWritingRGB else {
            lastUnderglowOutcome = .pendingHardwareVerification
            return .pendingHardwareVerification
        }
        // Reserve the flash-write window before suspension, even if readback later fails.
        isWritingRGB = true
        lastRGBWriteAt = now
        defer { isWritingRGB = false }
        guard let verifiedTelemetry = await executor.writeUnderglow(rgb),
              ride.data.stopped, verifiedTelemetry.underglow.live == rgb else {
            // Never fabricate optimistic .measured telemetry when hardware write/readback is unavailable.
            lastUnderglowOutcome = .pendingHardwareVerification
            return .pendingHardwareVerification
        }
        lastWrittenRGB = rgb
        // Only update telemetry from verified BLE readback.
        ride.data.telemetry.underglow = verifiedTelemetry.underglow
        let outcome = UnderglowWriteOutcome.written(rgb, at: now)
        lastUnderglowOutcome = outcome
        return outcome
    }

    @discardableResult
    func applyPreset(
        _ preset: Preset,
        ride: CockpitRide,
        now: Date = .now
    ) async -> PresetOutcome {
        guard !ride.data.moving else {
            lastPresetOutcome = .blockedWhileMoving
            return .blockedWhileMoving
        }
        guard ride.data.connected else {
            lastPresetOutcome = .blockedDisconnected
            return .blockedDisconnected
        }
        guard ride.data.stopped else {
            lastPresetOutcome = .blockedWhileMoving
            return .blockedWhileMoving
        }
        guard !isApplyingPreset else { return .pendingHardwareVerification(preset) }
        isApplyingPreset = true
        defer { isApplyingPreset = false }

        guard let executor, let readback = await executor.applyPresetAndReadback(preset) else {
            // Never fabricate optimistic .measured telemetry on UI taps.
            lastPresetOutcome = .pendingHardwareVerification(preset)
            return .pendingHardwareVerification(preset)
        }

        // The preset writes kick start, recovery and traction control, not the ride mode,
        // and each write was already confirmed by readback.
        guard ride.data.stopped else {
            let outcome = PresetOutcome.readbackMismatch("Couldn’t confirm the \(preset.rawValue) preset")
            lastPresetOutcome = outcome
            return outcome
        }

        if readback.rideMode.live != nil { ride.data.telemetry.rideMode = readback.rideMode }
        let outcome = PresetOutcome.verified(preset, at: now)
        lastPresetOutcome = outcome
        return outcome
    }
}
