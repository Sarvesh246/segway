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
        let kmh = UInt16(max(1, min(10, Int((preset.startMPH * 1.609344).rounded()))))
        let recoveryVal: UInt16 = preset.recoveryLevel == "Low" ? 0 : (preset.recoveryLevel == "High" ? 2 : 1)
        guard case .confirmed = await appState.writeScooterSetting(index: 0x7F, value: kmh),
              case .confirmed = await appState.writeScooterSetting(index: 0x76, value: recoveryVal),
              case .confirmed = await appState.writeScooterSetting(index: 0xF3, value: preset.tractionControl ? 1 : 0)
        else { return nil }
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
        case .mode(let mode):
            guard isBLEConnected, !ride.data.moving else { return }
            let gear: E3Gear = switch mode { case .eco: .eco; case .drive: .drive; case .sport: .sport }
            performControl { await self.setRideMode(gear) }
        case .gear(let gear):
            guard isBLEConnected, !ride.data.moving else { return }
            performControl { await self.setRideMode(gear) }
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
                if case .confirmed = result { self.controlMessage = enabled ? "Deck lights on" : "Deck lights off" }
                return result
            }
        case .headlight:
            guard !isWriteLocked else { return }
            controlMessage = "Use the handlebar button for the front headlight."
            controlMessageIsError = false
        case .chargeGuard(let enabled):
            guard !isWriteLocked else { return }
            ride.data.charging?.guardEnabled = enabled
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
            isPlannerPresented = true
        case .walkBack(let rack):
            guard !ride.data.moving else { return }
            RideMap.walkBack(to: rack)
        }
    }

    private func performControl(_ operation: @escaping @MainActor () async -> ControlWriteOutcome) {
        guard !controlBusy else { return }
        controlBusy = true
        controlMessage = nil
        Task {
            _ = await operation()
            controlBusy = false
        }
    }

    func autoConnectIfReady() async {
        let enabled = UserDefaults.standard.object(forKey: "ble.autoConnect") as? Bool ?? true
        bleManager.autoConnectEnabled = enabled
        guard enabled, !isBLEConnected, !bleManager.isConnecting, !ride.data.moving else { return }
        if let until = releasePauseUntil, Date() < until { return }
        await bleManager.connect(appState: self, silentIfUnpaired: true)
    }

    func applyDriveAmbientEffect(_ effect: AmbientEffect) async -> AmbientWriteOutcome { await setAmbientEffect(effect, for: .drive) }
    func ambientCooldownRemaining() async -> TimeInterval { if let bleActor { return await bleActor.ambientCooldownRemaining() }; return AmbientCooldownStore().remaining() }

    func setRideMode(_ gear: E3Gear) async -> ControlWriteOutcome {
        guard let bleActor else { return record(.blockedDisconnected) }
        let paired: AmbientEffect? = gear.riding.flatMap { mode in
            let raw = UserDefaults.standard.object(forKey: "ambient.paired.\(mode.rawValue)") as? Int
            return raw.flatMap { UInt16(exactly: $0) }.flatMap { AmbientEffect(rawValue: $0) }
        }
        let outcome = await bleActor.setRideMode(gear, pairedEffect: paired)
        await syncFromActor(bleActor)
        return record(outcome)
    }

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
        let outcome = await bleActor.powerOffScooter()
        if case .sent(let msg, _) = outcome, !isBLEConnected {
            controlMessage = msg
            controlMessageIsError = false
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
            controlMessage = msg
            controlMessageIsError = false
        case .readbackMismatch(let msg):
            controlMessage = msg
            controlMessageIsError = true
        case .blockedMovingOrStaleSpeed:
            if !isBLEConnected {
                controlMessage = "Scooter disconnected."
            } else if ride.data.telemetry.speedMPH.live == nil {
                controlMessage = "Waiting for scooter…"
            } else {
                controlMessage = "Stop completely before changing scooter controls."
            }
            controlMessageIsError = true
        case .blockedDisconnected:
            controlMessage = "Connect to your scooter first."
            controlMessageIsError = true
        case .writeFailed:
            controlMessage = "Scooter didn't accept the command. Try again."
            controlMessageIsError = true
        case .skippedDuplicate:
            break
        }
        controlExpiry?.cancel()
        controlExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.controlMessage = nil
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
