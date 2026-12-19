import Foundation

extension AppState: CopilotAgentHost {
    func controllerSettings() async -> ScooterControllerSettings? {
        await readControllerSettings()
    }

    func show(place: StopNode) {
        guard !ride.data.moving else { return }
        present(after: .milliseconds(150)) { app in
            app.ride.mapRequest = .init(destination: place)
            app.mapsOpensSearch = false
            app.isPlannerPresented = true
        }
    }

    func run(_ command: CopilotCommand) async -> CopilotCommandResult {
        guard !ride.data.moving else { return .failed("Come to a stop first.") }
        switch command {
        case .open(let screen):
            open(screen)
            return .done("Opening \(screen.title).")
        case .navigate(let query):
            present { app in
                app.ride.mapRequest = .init(query: query)
                app.mapsOpensSearch = false
                app.isPlannerPresented = true
            }
            return .done("Opening Maps. Pick the one you want.")
        case .units(let metric):
            defaults.set(metric, forKey: "controls.metric")
            return .done(metric ? "Showing kilometers." : "Showing miles.")
        case .voice(let mode):
            defaults.set(mode.rawValue, forKey: "nav.audio.mode")
            if mode == .muted { ride.speechCoordinator.cancelCurrentSpeech() }
            return .done("Voice guidance: \(mode.label).")
        case .keepScreenOn(let on):
            defaults.set(on, forKey: "cockpit.awake")
            return .done(on ? "The screen will stay on while riding." : "The screen can sleep now.")
        case .endRoute:
            guard ride.guidanceID != nil else { return .failed("There’s no route running.") }
            if let modelContainer {
                ride.finishRecording(in: modelContainer, completed: ride.arrivedAtFinalStop)
            }
            ride.navigate?(.end)
            return .done("Route ended.")
        case .nextStop:
            guard ride.hasNext else { return .failed("There’s no next stop.") }
            ride.navigate?(.next)
            return .done("Heading to the next stop.")
        case .releaseToSegway:
            guard isBLEConnected else { return .failed("Your scooter isn’t connected.") }
            await releaseToSegwayApp()
            return .done("Released for 5 minutes so Segway Mobility can connect.")
        case .powerOn:
            if let failure = await wakeForCopilot() { return .failed(failure) }
            return .done("Your scooter is on.")
        default:
            return await write(command)
        }
    }

    /// Commands that need the link up first.
    private func write(_ command: CopilotCommand) async -> CopilotCommandResult {
        if !isBLEConnected {
            await connectBLE()
            await wait(seconds: 10) { isBLEConnected }
            guard isBLEConnected else {
                return .failed(lastBLEError ?? "I couldn’t reach your scooter. Move closer and try again.")
            }
        }
        switch command {
        case .connect:
            return .done("Connected to your scooter.")
        case .lock, .unlock:
            let locked = command == .lock
            return result(await exclusive(busy: ControlWriteOutcome.skippedDuplicate) { await setScooterLocked(locked) },
                          done: locked ? "Your scooter is locked." : "Your scooter is unlocked.")
        case .powerOff:
            return result(await exclusive(busy: ControlWriteOutcome.skippedDuplicate) { await powerOffScooter() },
                          done: "Your scooter is off.")
        case .deckLights(let on):
            if let asleep { return asleep }
            return result(await exclusive(busy: ControlWriteOutcome.skippedDuplicate) { await setAmbientEnabled(on) },
                          done: on ? "Deck lights are on." : "Deck lights are off.")
        case .lightEffect(let effect, let mode):
            if let asleep { return asleep }
            return await setEffect(effect, mode: mode ?? ride.data.telemetry.rideMode.live ?? .drive)
        case .tailLight(let mode):
            if let asleep { return asleep }
            return result(await exclusive(busy: ControlWriteOutcome.skippedDuplicate) { await setTailLightMode(mode) },
                          done: "Tail light set to \(mode.label).")
        case .kickStart(let mph):
            let kmh = UInt16(max(1, min(10, Int((mph * 1.609344).rounded()))))
            return await setting(0x7F, kmh, done: "Kick-start speed set to \(mph.formatted()) mph.")
        case .traction(let on):
            return await setting(0xF3, on ? 1 : 0, done: "Traction control is \(on ? "on" : "off").")
        case .recovery(let level):
            return await setting(0x76, level == "Low" ? 0 : level == "High" ? 2 : 1,
                                 done: "Energy recovery set to \(level).")
        case .preset(let preset):
            return await apply(preset)
        default:
            return .failed("I can’t do that yet.")
        }
    }

    private var asleep: CopilotCommandResult? {
        ride.data.telemetry.isScooterAwake.live == false
            ? .failed("Your scooter is in standby. Turn it on first.") : nil
    }

    private func setting(_ index: UInt8, _ value: UInt16, done: String) async -> CopilotCommandResult {
        if let asleep { return asleep }
        let outcome = await exclusive(busy: ControlWriteOutcome.skippedDuplicate) {
            await writeScooterSetting(index: index, value: value)
        }
        return result(outcome, done: done)
    }

    private func apply(_ preset: VehicleAutomationService.Preset) async -> CopilotCommandResult {
        switch await ride.automation.applyPreset(preset, ride: ride) {
        case .verified: .done("\(preset.rawValue) preset is active.")
        case .blockedWhileMoving: .failed("Park before switching presets.")
        case .blockedDisconnected: .failed("Connect your scooter first.")
        case .pendingHardwareVerification: .failed("Couldn’t confirm every setting. Check Controls.")
        case .readbackMismatch(let message): .failed(message)
        }
    }

    private func setEffect(_ effect: AmbientEffect, mode: RideMode) async -> CopilotCommandResult {
        let outcome = await exclusive(busy: AmbientWriteOutcome.skippedDuplicate) {
            await setAmbientEffect(effect, for: mode)
        }
        let name = mode.rawValue.capitalized
        return switch outcome {
        case .confirmed, .skippedUnchanged: .done("\(name) lights are set to \(effect.label).")
        case .skippedCooldown(let seconds): .failed("Lights can change again in \(Int(ceil(seconds)))s.")
        case .skippedDuplicate: .failed("Your scooter is busy. Try again in a moment.")
        case .blockedMovingOrStaleSpeed: .failed("Wait until the scooter reports zero speed.")
        case .blockedDisconnected: .failed("Connect your scooter first.")
        case .blockedMasterDisabled: .failed("Turn on the deck lights first.")
        case .writeFailed: .failed("The scooter didn’t take the change.")
        case .readbackMismatch: .failed("The scooter didn’t confirm the change.")
        }
    }

    private func result(_ outcome: ControlWriteOutcome, done: String) -> CopilotCommandResult {
        switch outcome {
        case .confirmed: .done(done)
        case .sent(let message, _): .done(message)
        case .readbackMismatch(let message): .failed(message)
        case .blockedMovingOrStaleSpeed: .failed("Stop completely, then try again.")
        case .blockedDisconnected: .failed("Your scooter disconnected.")
        case .writeFailed: .failed("The scooter didn’t accept the command.")
        case .skippedDuplicate: .failed("Your scooter is busy. Try again in a moment.")
        }
    }

    private func open(_ screen: CopilotScreen) {
        present { app in
            if screen != .maps && screen != .search && screen != .pairing { app.isPlannerPresented = false }
            switch screen {
            case .home: app.isCockpitManuallyPresented = false
            case .cockpit: app.presentCockpit()
            case .maps, .search:
                app.mapsOpensSearch = screen == .search
                app.isPlannerPresented = true
            case .planner: app.activeDrawer = .planner
            case .controls: app.activeDrawer = .controls
            case .battery: app.activeDrawer = .battery
            case .history: app.activeDrawer = .history
            case .settings: app.activeDrawer = .settings
            case .pairing: app.isCredentialImportPresented = true
            }
        }
    }

    /// Lets the reply be read, closes the chat, then moves. Sheets can't swap in one transaction.
    private func present(after pause: Duration = .milliseconds(900),
                         _ change: @escaping @MainActor (AppState) -> Void) {
        Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard let self, !self.ride.data.moving else { return }
            self.isCopilotPresented = false
            self.activeDrawer = nil
            self.isCockpitManuallyPresented = false
            self.ride.sheetDismissals += 1
            try? await Task.sleep(for: .milliseconds(500))
            guard !self.ride.data.moving else { return }
            change(self)
        }
    }
}
