import Foundation

final class AppStateCommandBridge: ScooterCommandExecuting, @unchecked Sendable {
    private weak var appState: AppState?

    @MainActor
    init(appState: AppState) {
        self.appState = appState
    }

    func applyPresetAndReadback(_ preset: VehicleAutomationService.Preset) async -> ScooterTelemetry? {
        await runPreset(preset)
    }

    @MainActor
    private func runPreset(_ preset: VehicleAutomationService.Preset) async -> ScooterTelemetry? {
        guard let appState else { return nil }
        guard let token = appState.beginControl() else { return nil }
        defer { appState.endControl(token) }
        // Remember the current values so a half-applied preset can be undone.
        let previous = await appState.readControllerSettings()
        let writes: [(index: UInt8, value: UInt16, old: UInt16?)] = [
            (0x7F, Self.kilometersPerHour(preset.startMPH), previous?.kickStartMPH.map(Self.kilometersPerHour)),
            (0x76, Self.recoveryValue(preset.recoveryLevel), previous?.recoveryLevel.map(Self.recoveryValue)),
            (0xF3, preset.tractionControl ? 1 : 0, previous?.tractionControl.map { $0 ? 1 : 0 })
        ]
        for (offset, write) in writes.enumerated() {
            guard case .confirmed = await appState.writeScooterSetting(index: write.index, value: write.value) else {
                for applied in writes.prefix(offset + 1) {
                    if let old = applied.old { _ = await appState.writeScooterSetting(index: applied.index, value: old) }
                }
                return nil
            }
        }
        return appState.ride.data.telemetry
    }

    private static func kilometersPerHour(_ mph: Double) -> UInt16 {
        UInt16(max(1, min(10, Int((mph * 1.609344).rounded()))))
    }

    private static func recoveryValue(_ level: String) -> UInt16 {
        level == "Low" ? 0 : (level == "High" ? 2 : 1)
    }
}

extension AppState {
    func handle(_ action: ParkedAction) {
        switch action {
        case .open(.planner):
            guard !ride.data.moving else { return }
            isPlannerPresented = true
        case .open(let drawer):
            guard !ride.data.moving else { return }
            activeDrawer = drawer
        case .copilot:
            guard !ride.data.moving else { return }
            isCopilotPresented = true
        case .connectBLE:
            guard !ride.data.moving, !isBLEConnected else { return }
            Task { await connectBLE() }
        case .release:
            Task { await releaseToSegwayApp() }
        case .chooseRGB:
            guard !isWriteLocked else { return }
            activeDrawer = .controls
        case .mode, .gear:
            emitCommandMessage("Use the handlebar button to switch ride modes.", isError: false)
        case .lock(let locked):
            guard isBLEConnected, !ride.data.moving else { return }
            performControl { await self.setScooterLocked(locked) }
        case .wake:
            guard isBLEConnected, !ride.data.moving else { return }
            performControl { await self.wakeScooter() }
        case .powerOff:
            guard isBLEConnected, !ride.data.moving else { return }
            performControl { await self.powerOffScooter() }
        case .deckLights(let enabled):
            guard isBLEConnected, ride.data.telemetry.isScooterAwake.live == true, !ride.data.moving else { return }
            performControl {
                let result = await self.setAmbientEnabled(enabled)
                if case .confirmed = result {
                    self.emitCommandMessage(enabled ? "Deck lights on" : "Deck lights off", isError: false)
                }
                return result
            }
        case .headlight:
            guard !isWriteLocked else { return }
            emitCommandMessage("Use the handlebar button for the front headlight.", isError: false)
        case .chargeGuard(let enabled):
            guard !isWriteLocked else { return }
            ride.data.charging?.guardEnabled = enabled
            defaults.set(enabled, forKey: "charge.guard")
        case .tonight:
            guard !ride.data.moving else { return }
            activeDrawer = .battery
        case .reviewErrand:
            guard !ride.data.moving else { return }
            if let pairing = ride.data.errandPairing, let plan = pairing.updatedPlan {
                ride.planning.result = PlannerResult(
                    plan: plan,
                    feasibility: pairing.feasibility ?? FeasibilityResult(
                        status: .undetermined, minimumSoCPercent: .unavailable(reason: "Recalculate this trip")
                    ),
                    maximumDwell: [:],
                    returnGains: [:]
                )
            }
            activeDrawer = .planner
        case .walkBack(let rack):
            guard !ride.data.moving else { return }
            RideMap.walkBack(to: rack)
        }
    }

    func performControl(_ operation: @escaping @MainActor () async -> ControlWriteOutcome) {
        guard let token = beginControl() else { return }
        controlMessage = nil
        Task {
            defer { endControl(token) }
            _ = await operation()
        }
    }

    func autoConnectIfReady() async {
        let enabled = UserDefaults.standard.object(forKey: "ble.autoConnect") as? Bool ?? true
        bleManager.autoConnectEnabled = enabled
        guard enabled, !isBLEConnected, !bleManager.isConnecting, !ride.data.moving else { return }
        if isReleasePaused { return }
        if let restored = bleManager.takePendingRestoredDevice() {
            await bleManager.connect(to: restored, appState: self, silentIfUnpaired: true, retrying: true)
        } else {
            await bleManager.connect(appState: self, silentIfUnpaired: true)
        }
    }

    func applyDriveAmbientEffect(_ effect: AmbientEffect) async -> AmbientWriteOutcome { await setAmbientEffect(effect, for: .drive) }
    func ambientCooldownRemaining() async -> TimeInterval { if let bleActor { return await bleActor.ambientCooldownRemaining() }; return AmbientCooldownStore().remaining() }

    func setAmbientEnabled(_ enabled: Bool) async -> ControlWriteOutcome {
        guard let bleActor else { return record(.blockedDisconnected) }
        let outcome = await bleActor.setAmbientEnabled(enabled)
        await syncFromActor(bleActor)
        return record(outcome)
    }

    func setAmbientEffect(_ effect: AmbientEffect, for mode: RideMode) async -> AmbientWriteOutcome {
        guard let bleActor else { return .blockedDisconnected }
        let outcome = await bleActor.setAmbientEffect(effect, for: mode)
        await syncFromActor(bleActor)
        return outcome
    }

    func setTailLightMode(_ mode: TailLightMode) async -> ControlWriteOutcome {
        guard let bleActor else { return record(.blockedDisconnected) }
        let outcome = await bleActor.setTailLightMode(mode)
        await syncFromActor(bleActor)
        return record(outcome)
    }

    func setScooterLocked(_ locked: Bool) async -> ControlWriteOutcome {
        guard let bleActor else { return record(.blockedDisconnected) }
        let outcome = await bleActor.setScooterLocked(locked)
        await syncFromActor(bleActor)
        return record(outcome)
    }

    func wakeScooter() async -> ControlWriteOutcome {
        guard let bleActor else { return record(.blockedDisconnected) }
        let outcome = await bleActor.wakeScooter()
        await syncFromActor(bleActor)
        return record(outcome)
    }

    func powerOffScooter() async -> ControlWriteOutcome {
        guard let bleActor else { return record(.blockedDisconnected) }
        bleManager.expectPowerOff()
        let outcome = await bleActor.powerOffScooter()
        switch outcome {
        case .confirmed, .sent: break
        default: bleManager.expectedPowerOffUntil = nil
        }
        if case .sent(let msg, _) = outcome, !isBLEConnected {
            emitCommandMessage(msg, isError: false, feedback: .success)
            return outcome
        }
        await syncFromActor(bleActor)
        return record(outcome)
    }

    func writeScooterSetting(index: UInt8, value: UInt16) async -> ControlWriteOutcome {
        guard let bleActor else { return .blockedDisconnected }
        let outcome = await bleActor.writeControllerSetting(index: index, value: value)
        await syncFromActor(bleActor)
        return outcome
    }

    func readControllerSettings() async -> ScooterControllerSettings? {
        guard let bleActor else { return nil }
        return await bleActor.readControllerSettings()
    }

    @discardableResult
    private func record(_ outcome: ControlWriteOutcome) -> ControlWriteOutcome {
        switch outcome {
        case .confirmed(let msg, _), .sent(let msg, _):
            emitCommandMessage(msg, isError: false, feedback: .success)
        case .readbackMismatch(let msg):
            emitCommandMessage(msg, isError: true, feedback: .error)
        case .blockedMovingOrStaleSpeed:
            let message: String
            if !isBLEConnected {
                message = "Scooter disconnected."
            } else if ride.data.telemetry.speedMPH.live == nil {
                message = "Waiting for scooter…"
            } else {
                message = "Stop completely before changing scooter controls."
            }
            emitCommandMessage(message, isError: true, feedback: .error)
        case .blockedDisconnected:
            emitCommandMessage("Connect to your scooter first.", isError: true, feedback: .error)
        case .writeFailed:
            emitCommandMessage("Scooter didn't accept the command. Try again.", isError: true, feedback: .error)
        case .skippedDuplicate:
            break
        }
        return outcome
    }

    private func syncFromActor(_ actor: ScooterBLEActor) async {
        let (_, tx, rx, sample, rtt) = await actor.snapshot()
        if isBLEConnected {
            applyLiveTelemetry(sample, tx: tx, rx: rx, rttMs: rtt)
        }
    }
}
