import SwiftUI

struct ControlsPresetsSheet: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    @Environment(\.dynamicTypeSize) private var typeSize
    let ride: CockpitRide
    var applyDriveEffect: ((AmbientEffect) async -> AmbientWriteOutcome)? = nil
    var applyAmbientEffect: ((AmbientEffect, RideMode) async -> AmbientWriteOutcome)? = nil
    var applyAmbientEnabled: ((Bool) async -> ControlWriteOutcome)? = nil
    var applyRideMode: ((E3Gear) async -> ControlWriteOutcome)? = nil
    var applyTailLightMode: ((TailLightMode) async -> ControlWriteOutcome)? = nil
    var applyScooterSetting: ((UInt8, UInt16) async -> ControlWriteOutcome)? = nil
    var loadScooterSettings: (() async -> ScooterControllerSettings?)? = nil
    var cooldownRemaining: (() async -> TimeInterval)? = nil

    @AppStorage("controls.startMPH") private var start = 2.0
    @AppStorage("controls.traction") private var traction = true
    @AppStorage("controls.recovery") private var recovery = "Medium"
    @AppStorage("controls.metric") private var metric = false
    @State private var saving = false
    @State private var loaded: ScooterControllerSettings?
    private var ready: Bool { ride.data.connected && ride.data.telemetry.isScooterAwake.live == true }
    @State private var lastPreset = ""
    @State private var modeStatus: String?
    @State private var prefStatus: String?
    @State private var isUpdatingMode = false

    private var currentGear: E3Gear? {
        if ride.data.telemetry.walkMode?.live == true { return .walk }
        switch ride.data.telemetry.rideMode.live {
        case .eco: return .eco
        case .drive: return .drive
        case .sport: return .sport
        case nil: return nil
        }
    }

    var body: some View {
        DrawerLayout(title: "Controls & Lights", moving: ride.data.moving) {
            rideModeSection
            AmbientEffectsSection(
                ride: ride,
                applyDriveEffect: applyDriveEffect,
                applyAmbientEffect: applyAmbientEffect,
                applyAmbientEnabled: applyAmbientEnabled,
                applyTailLightMode: applyTailLightMode,
                cooldownRemaining: cooldownRemaining
            )
            if ready {
                preferencesSection.disabled(saving || ride.automation.isApplyingPreset)
                presetsSection.disabled(saving || ride.automation.isApplyingPreset || !ride.data.stopped)
            }
            Section("Handlebar shortcuts") {
                Label("Press once for the headlight", systemImage: "headlight.high.beam")
                Label("Press twice to switch ride mode", systemImage: "speedometer")
                Label("Press three times for deck lights", systemImage: "sparkles")
                Text("Use the power button while the scooter is on. Front light control is on the handlebar.").drawerNote()
            }.drawerRows()
        }
        .cockpitHaptic(trigger: lastPreset)
        .task(id: ready) { await reload() }
    }

    private func reload() async {
        guard ready else { loaded = nil; return }
        let values = await loadScooterSettings?()
        guard ready, !Task.isCancelled else { return }
        loaded = values
        if let mph = values?.kickStartMPH { start = mph }
        if let tcs = values?.tractionControl { traction = tcs }
        if let rec = values?.recoveryLevel { recovery = rec }
    }

    @ViewBuilder private var rideModeSection: some View {
        Section("Ride mode") {
            if ready {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: S.sm) {
                    ForEach([E3Gear.eco, .drive, .sport, .walk], id: \.rawValue) { gear in
                        let active = currentGear == gear
                        Button { updateMode(gear) } label: {
                            Label(gear.displayLabel, systemImage: active ? "checkmark.circle.fill" : "circle")
                                .frame(maxWidth: .infinity).gloveTapTarget()
                                .foregroundStyle(active ? P.canvas : P.textPrimary)
                                .background(active ? P.powerDraw : P.surface2,
                                            in: RoundedRectangle(cornerRadius: DesignSystem.Metrics.controlRadius))
                        }.buttonStyle(.plain).disabled(isUpdatingMode || applyRideMode == nil || active)
                    }
                }
                if isUpdatingMode {
                    Label("Updating mode…", systemImage: "clock").drawerNote()
                } else if let modeStatus {
                    Text(modeStatus).drawerNote()
                } else if let label = ride.data.telemetry.modeLabel.live {
                    Text("Active: \(label)").drawerNote()
                }
            } else {
                Text(ride.data.connected ? "Turn on the scooter to change ride settings." : "Connect while parked to change ride settings.").drawerNote()
                if ride.data.connected && ride.data.telemetry.isScooterAwake.live == false {
                    Button("Turn on scooter") { ride.send?(.wake) }
                }
            }
        }.drawerRows()
    }

    private var presetsSection: some View {
        Section("Quick presets") {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout())
                : AnyLayout(HStackLayout(spacing: S.md))
            layout {
                preset(.campus, symbol: "graduationcap")
                preset(.valet, symbol: "key")
            }.buttonStyle(.plain)
            if let presetStatus {
                Text(presetStatus).drawerNote()
            }
        }.drawerRows()
    }

    private var preferencesSection: some View {
        Section("Ride preferences") {
            if loaded?.kickStartMPH != nil {
                LabeledContent("Kick-start speed", value: speedLabel)
                Slider(value: $start, in: 1...5, step: 0.5) { Text("Kick-start speed") } onEditingChanged: { editing in
                    guard !editing else { return }
                    let kmh = UInt16(max(1, min(10, Int((start * 1.609344).rounded()))))
                    writePref(index: 0x7F, value: kmh, label: "Kick-start speed")
                }
                .accessibilityValue(speedLabel)
            }
            if loaded?.tractionControl != nil {
                Toggle("Traction control (TCS)", isOn: Binding(
                    get: { traction },
                    set: { on in
                        traction = on
                        writePref(index: 0xF3, value: on ? 1 : 0, label: "TCS")
                    }
                ))
            }
            if loaded?.recoveryLevel != nil {
                Picker("Energy recovery", selection: Binding(
                    get: { recovery },
                    set: { level in
                        recovery = level
                        let val: UInt16 = level == "Low" ? 0 : (level == "High" ? 2 : 1)
                        writePref(index: 0x76, value: val, label: "Energy recovery")
                    }
                )) {
                    ForEach(["Low", "Medium", "High"], id: \.self) { Text($0) }
                }
            }
            if loaded?.kickStartMPH == nil || loaded?.tractionControl == nil || loaded?.recoveryLevel == nil {
                Button("Refresh scooter settings") { Task { await reload() } }
            }
            if let prefStatus {
                Text(prefStatus).drawerNote()
            }
        }.drawerRows()
    }

    private func updateMode(_ gear: E3Gear) {
        guard let applyRideMode, !ride.data.moving, !isUpdatingMode else { return }
        isUpdatingMode = true
        modeStatus = nil
        Task {
            let outcome = await applyRideMode(gear)
            isUpdatingMode = false
            switch outcome {
            case .confirmed(let name, _), .sent(let name, _): modeStatus = "Switched to \(name)."
            case .readbackMismatch(let msg): modeStatus = msg
            case .blockedMovingOrStaleSpeed: modeStatus = "Park at 0 mph before changing mode."
            case .blockedDisconnected: modeStatus = "Connect scooter first."
            case .skippedDuplicate: modeStatus = "Another change is in progress."
            case .writeFailed: modeStatus = "Couldn't switch mode. Try again."
            }
        }
    }

    private func writePref(index: UInt8, value: UInt16, label: String) {
        guard ride.data.connected, !ride.data.moving, let applyScooterSetting else { return }
        saving = true
        Task {
            let outcome = await applyScooterSetting(index, value)
            switch outcome {
            case .confirmed, .sent: prefStatus = "\(label) updated."
            case .readbackMismatch(let msg): prefStatus = msg
            case .blockedMovingOrStaleSpeed: prefStatus = "Park at 0 mph to change settings."
            case .blockedDisconnected: prefStatus = "Connect scooter first."
            case .writeFailed: prefStatus = "Couldn't update \(label)."
            case .skippedDuplicate: prefStatus = "Another change is in progress."
            }
            await reload()
            saving = false
        }
    }

    private var speedLabel: String { speedText(start) }

    private func speedText(_ mph: Double) -> String {
        (metric ? mph * 1.609344 : mph).formatted(.number.precision(.fractionLength(1)))
            + (metric ? " km/h" : " mph")
    }

    private var presetStatus: String? {
        switch ride.automation.lastPresetOutcome {
        case .verified(let preset, _): "\(preset.rawValue) preset active."
        case .pendingHardwareVerification: "Couldn’t confirm all settings. Check each one above."
        case .blockedWhileMoving: "Park before switching presets."
        case .blockedDisconnected: "Saved on phone. Connect scooter to apply."
        case .readbackMismatch(let message): message
        case nil: nil
        }
    }

    private func preset(_ item: VehicleAutomationService.Preset, symbol: String) -> some View {
        let active = loaded?.tractionControl == true && loaded?.kickStartMPH == item.startMPH && loaded?.recoveryLevel == item.recoveryLevel && currentGear?.riding == item.expectedRideMode
        return Button {
            guard !ride.data.moving else { return }
            lastPreset = item.rawValue
            Task { await ride.automation.applyPreset(item, ride: ride); await reload() }
        } label: {
            VStack(spacing: S.xs) {
                Label(item.rawValue, systemImage: active ? "checkmark.circle.fill" : symbol)
                    .foregroundStyle(active ? P.regen : P.powerDraw)
                Text("\(speedText(item.startMPH)) · \(item.recoveryLevel)").drawerNote()
            }
            .frame(maxWidth: .infinity).gloveTapTarget()
            .padding(.vertical, S.sm)
            .background(P.surface2, in: RoundedRectangle(cornerRadius: DesignSystem.Metrics.controlRadius))
        }
    }
}

#Preview("Local presets") {
    ControlsPresetsSheet(ride: CockpitRide())
        .defaultAppStorage(UserDefaults(suiteName: "preview.controls") ?? .standard)
}
