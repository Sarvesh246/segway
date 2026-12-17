import SwiftUI

struct ControlsPresetsSheet: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics
    @Environment(\.dismiss) private var dismiss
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
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: S.lg) {
                        QuickJumpStrip(items: [
                            ("modes", "Modes", "speedometer"),
                            ("lights", "Deck Lights", "sparkles"),
                            ("tuning", "Tuning", "slider.horizontal.3"),
                            ("presets", "Presets", "bolt.badge.checkmark")
                        ]) { id in
                            withAnimation { proxy.scrollTo(id, anchor: .top) }
                        }
                        .padding(.horizontal, -S.lg)

                        rideModeCard.id("modes")

                        AmbientEffectsSection(
                            ride: ride,
                            applyDriveEffect: applyDriveEffect,
                            applyAmbientEffect: applyAmbientEffect,
                            applyAmbientEnabled: applyAmbientEnabled,
                            applyTailLightMode: applyTailLightMode,
                            cooldownRemaining: cooldownRemaining
                        )
                        .id("lights")

                        if ready {
                            preferencesCard.id("tuning").disabled(saving || ride.automation.isApplyingPreset)
                            presetsCard.id("presets").disabled(saving || ride.automation.isApplyingPreset || !ride.data.stopped)
                        }
                    }.padding(S.lg)
                }.scrollIndicators(.hidden)
            }
            .background(P.canvas.ignoresSafeArea()).foregroundStyle(P.textPrimary)
            .font(F.detail).monospacedDigit().buttonStyle(.plain)
            .navigationTitle("Controls & Lights").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
        .preferredColorScheme(.dark).tint(P.powerDrawAccent)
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

    private var rideModeCard: some View {
        VStack(alignment: .leading, spacing: S.md) {
            Label("Ride Modes & Light Signatures", systemImage: "speedometer").font(F.reading)
            if ready {
                HStack(spacing: S.sm) {
                    ForEach([E3Gear.eco, .drive, .sport], id: \.rawValue) { gear in
                        modeButton(gear)
                    }
                }
                modeButton(.walk)
                if isUpdatingMode {
                    Label("Updating mode…", systemImage: "clock").font(F.pill).foregroundStyle(P.textSecondary)
                } else if let modeStatus {
                    Text(modeStatus).font(F.pill).foregroundStyle(P.textSecondary)
                } else if let label = ride.data.telemetry.modeLabel.live {
                    Text("Active: \(label)").font(F.pill).foregroundStyle(P.textSecondary)
                }
            } else {
                Text(ride.data.connected ? "Turn on the scooter to change ride settings." : "Connect while parked to change ride settings.")
                    .font(F.pill).foregroundStyle(P.textSecondary)
                if ride.data.connected && ride.data.telemetry.isScooterAwake.live == false {
                    Button { ride.send?(.wake) } label: {
                        Text("Turn on scooter").frame(maxWidth: .infinity).gloveTapTarget()
                            .foregroundStyle(P.canvas).background(P.regen, in: M.capsule)
                    }
                }
            }
        }
        .cockpitCard()
    }

    private func modeButton(_ gear: E3Gear) -> some View {
        let active = currentGear == gear
        return Button { updateMode(gear) } label: {
            Label(gear.displayLabel, systemImage: active ? "checkmark.circle.fill" : "circle")
                .frame(maxWidth: .infinity).gloveTapTarget()
                .foregroundStyle(active ? P.canvas : P.textPrimary)
                .background(active ? P.powerDraw : P.surface2,
                            in: RoundedRectangle(cornerRadius: M.controlRadius))
        }
        .disabled(isUpdatingMode || applyRideMode == nil || active)
    }

    private var preferencesCard: some View {
        VStack(alignment: .leading, spacing: S.md) {
            Label("Ride Tuning", systemImage: "slider.horizontal.3").font(F.reading)
            if loaded?.kickStartMPH != nil {
                HStack { Text("Kick-start speed"); Spacer(); Text(speedLabel).foregroundStyle(P.textSecondary) }
                Slider(value: $start, in: 1...5, step: 0.5) { Text("Kick-start speed") } onEditingChanged: { editing in
                    guard !editing else { return }
                    let kmh = UInt16(max(1, min(10, Int((start * 1.609344).rounded()))))
                    writePref(index: 0x7F, value: kmh, label: "Kick-start speed")
                }
            }
            if loaded?.tractionControl != nil {
                Toggle("Traction control (TCS)", isOn: Binding(
                    get: { traction },
                    set: { on in traction = on; writePref(index: 0xF3, value: on ? 1 : 0, label: "TCS") }
                )).tint(P.regen)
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
                }.pickerStyle(.segmented)
            }
            if loaded?.kickStartMPH == nil || loaded?.tractionControl == nil || loaded?.recoveryLevel == nil {
                Button("Refresh scooter settings") { Task { await reload() } }.foregroundStyle(P.powerDrawAccent)
            }
            if let prefStatus { Text(prefStatus).font(F.pill).foregroundStyle(P.textSecondary) }
        }
        .cockpitCard()
    }

    private var presetsCard: some View {
        VStack(alignment: .leading, spacing: S.md) {
            Label("Quick Presets", systemImage: "bolt.badge.checkmark").font(F.reading)
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(spacing: S.md))
            layout { preset(.campus, symbol: "graduationcap"); preset(.valet, symbol: "key") }
            if let presetStatus { Text(presetStatus).font(F.pill).foregroundStyle(P.textSecondary) }
        }.cockpitCard()
    }

    private func updateMode(_ gear: E3Gear) {
        guard let applyRideMode, !ride.data.moving, !isUpdatingMode else { return }
        isUpdatingMode = true; modeStatus = nil
        Task {
            let outcome = await applyRideMode(gear)
            isUpdatingMode = false
            modeStatus = outcomeMessage(outcome, verb: "Switched to", fail: "Couldn't switch mode. Try again.")
        }
    }

    private func writePref(index: UInt8, value: UInt16, label: String) {
        guard ride.data.connected, !ride.data.moving, let applyScooterSetting else { return }
        saving = true
        Task {
            let outcome = await applyScooterSetting(index, value)
            prefStatus = outcomeMessage(outcome, verb: "Updated", fail: "Couldn't update \(label).", fixed: "\(label) updated.")
            await reload()
            saving = false
        }
    }

    private func outcomeMessage(_ outcome: ControlWriteOutcome, verb: String, fail: String, fixed: String? = nil) -> String {
        switch outcome {
        case .confirmed(let name, _), .sent(let name, _): fixed ?? "\(verb) \(name)."
        case .readbackMismatch(let msg): msg
        case .blockedMovingOrStaleSpeed: "Park at 0 mph before changing settings."
        case .blockedDisconnected: "Connect scooter first."
        case .skippedDuplicate: "Another change is in progress."
        case .writeFailed: fail
        }
    }

    private var speedLabel: String { speedText(start) }
    private func speedText(_ mph: Double) -> String {
        (metric ? mph * 1.609344 : mph).formatted(.number.precision(.fractionLength(1))) + (metric ? " km/h" : " mph")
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
                Text("\(speedText(item.startMPH)) · \(item.recoveryLevel)").font(F.pill).foregroundStyle(P.textSecondary)
            }
            .frame(maxWidth: .infinity).gloveTapTarget().padding(.vertical, S.sm)
            .background(P.surface2, in: RoundedRectangle(cornerRadius: M.controlRadius))
        }
    }
}
