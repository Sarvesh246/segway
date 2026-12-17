import Foundation

final class AppStateCommandBridge: ScooterCommandExecuting, @unchecked Sendable {
    private weak var appState: AppState?

    @MainActor
    init(appState: AppState) {
        self.appState = appState
    }

    func writeUnderglow(_ rgb: RGBUnderglow) async -> ScooterTelemetry? {
        nil
    }

    func applyPresetAndReadback(_ preset: VehicleAutomationService.Preset) async -> ScooterTelemetry? {
        await runPreset(preset)
    }

    @MainActor
    private func runPreset(_ preset: VehicleAutomationService.Preset) async -> ScooterTelemetry? {
        guard let appState else { return nil }
        let gear: E3Gear = switch preset.expectedRideMode {
        case .eco: .eco
        case .drive: .drive
        case .sport: .sport
        }
        let outcome = await appState.setRideMode(gear)
        if case .confirmed = outcome {
            return appState.ride.data.telemetry
        }
        return nil
    }
}

extension AppState {
    func autoConnectIfReady() async {
        let enabled = UserDefaults.standard.object(forKey: "ble.autoConnect") as? Bool ?? true
        bleManager.autoConnectEnabled = enabled
        guard enabled, !isBLEConnected, !bleManager.isConnecting, !ride.data.moving else { return }
        if let until = releasePauseUntil, Date() < until { return }
        await bleManager.connect(appState: self, silentIfUnpaired: true)
    }

    func applyDriveAmbientEffect(_ effect: AmbientEffect) async -> AmbientWriteOutcome {
        await setAmbientEffect(effect, for: .drive)
    }

    func ambientCooldownRemaining() async -> TimeInterval {
        if let bleActor { return await bleActor.ambientCooldownRemaining() }
        return AmbientCooldownStore().remaining()
    }

    func setRideMode(_ gear: E3Gear) async -> ControlWriteOutcome {
        guard let bleActor else { return .blockedDisconnected }
        let outcome = await bleActor.setRideMode(gear)
        await syncFromActor(bleActor)
        return outcome
    }

    func setAmbientEnabled(_ enabled: Bool) async -> ControlWriteOutcome {
        guard let bleActor else { return .blockedDisconnected }
        let outcome = await bleActor.setAmbientEnabled(enabled)
        await syncFromActor(bleActor)
        return outcome
    }

    func setAmbientEffect(_ effect: AmbientEffect, for mode: RideMode) async -> AmbientWriteOutcome {
        guard let bleActor else { return .blockedDisconnected }
        let outcome = await bleActor.setAmbientEffect(effect, for: mode)
        await syncFromActor(bleActor)
        return outcome
    }

    func setTailLightMode(_ mode: TailLightMode) async -> ControlWriteOutcome {
        guard let bleActor else { return .blockedDisconnected }
        let outcome = await bleActor.setTailLightMode(mode)
        await syncFromActor(bleActor)
        return outcome
    }

    func setScooterLocked(_ locked: Bool) async -> ControlWriteOutcome {
        guard let bleActor else { return .blockedDisconnected }
        let outcome = await bleActor.setScooterLocked(locked)
        await syncFromActor(bleActor)
        if case .readbackMismatch(let msg) = outcome { setBLEError(msg) }
        else if case .writeFailed = outcome { setBLEError("Couldn't update lock state.") }
        return outcome
    }

    func wakeScooter() async -> ControlWriteOutcome {
        guard let bleActor else { return .blockedDisconnected }
        let outcome = await bleActor.wakeScooter()
        await syncFromActor(bleActor)
        return outcome
    }

    func writeScooterSetting(index: UInt8, value: UInt16) async -> ControlWriteOutcome {
        guard let bleActor else { return .blockedDisconnected }
        let outcome = await bleActor.writeControllerSetting(index: index, value: value)
        await syncFromActor(bleActor)
        return outcome
    }

    private func syncFromActor(_ actor: ScooterBLEActor) async {
        let (_, tx, rx, sample, rtt) = await actor.snapshot()
        if isBLEConnected {
            applyLiveTelemetry(sample, tx: tx, rx: rx, rttMs: rtt)
        }
    }
}
