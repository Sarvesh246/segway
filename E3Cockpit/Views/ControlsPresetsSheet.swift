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
    @State private var powerTaps = 0
    @State private var prefStatus: String?

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: S.lg) {
                        if ready {
                            QuickJumpStrip(items: QuickJumpStrip.controlSections) { id in
                                withAnimation { proxy.scrollTo(id, anchor: .top) }
                            }
                            .padding(.horizontal, -S.lg)
                        }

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
                            preferencesCard.id("tuning")
                                .disabled(saving || ride.automation.isApplyingPreset || !ride.data.stopped)
                            presetsCard.id("presets").disabled(saving || ride.automation.isApplyingPreset || !ride.data.stopped)
                        }
                    }.padding(S.lg)
                }.scrollIndicators(.hidden)
            }
            .background(P.canvas.ignoresSafeArea()).foregroundStyle(P.textPrimary)
            .font(F.detail).monospacedDigit().buttonStyle(.cockpitPress)
            .navigationTitle("Controls & Lights").navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(P.canvas, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
        .obsidianSheetChrome()
        .tint(P.powerDrawAccent)
        .cockpitHaptic(DesignSystem.Haptics.selection, trigger: lastPreset)
        .cockpitHaptic(DesignSystem.Haptics.selection, trigger: traction)
        .cockpitHaptic(DesignSystem.Haptics.selection, trigger: recovery)
        .cockpitHaptic(DesignSystem.Haptics.impact, trigger: powerTaps)
        .animation(DesignSystem.Motion.snappy, value: ready)
        .animation(DesignSystem.Motion.snappy, value: saving)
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
        VStack(alignment: .leading, spacing: S.sm) {
            HStack {
                Label("Ride mode", systemImage: "speedometer").font(F.reading)
                Spacer()
                if ready, let label = ride.data.telemetry.modeLabel.live {
                    Text(label)
                        .font(F.pill)
                        .foregroundStyle(P.textPrimary)
                        .padding(.horizontal, S.sm)
                        .padding(.vertical, 2)
                        .background(P.surface2, in: M.capsule)
                        .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
                }
            }
            if ready {
                Text("Switch Eco, Drive, or Sport using the handlebar button.")
                    .font(F.pill).foregroundStyle(P.textSecondary)
            } else {
                Text(ride.data.connected ? "Turn on the scooter to change ride settings." : "Connect while parked to change ride settings.")
                    .font(F.pill).foregroundStyle(P.textSecondary)
                if ride.data.connected && ride.data.telemetry.isScooterAwake.live == false {
                    Button {
                        powerTaps += 1
                        ride.send?(.wake)
                    } label: {
                        Text("Turn on scooter").frame(maxWidth: .infinity).gloveTapTarget()
                            .foregroundStyle(P.canvas).background(P.regen, in: M.capsule)
                    }
                }
            }
        }
        .cockpitCard()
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
            if saving {
                HStack(spacing: S.sm) {
                    ObsidianInlineProgressRing(size: 13)
                    Text("Updating scooter…").font(F.pill).foregroundStyle(P.textSecondary)
                }
            } else if loaded?.kickStartMPH == nil || loaded?.tractionControl == nil || loaded?.recoveryLevel == nil {
                Button { Task { await reload() } } label: { Text("Refresh scooter settings").gloveTapTarget() }
                    .foregroundStyle(P.powerDrawAccent)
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

    private func writePref(index: UInt8, value: UInt16, label: String) {
        guard ride.data.stopped, let applyScooterSetting else { return }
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
        let active = loaded?.tractionControl == true && loaded?.kickStartMPH == item.startMPH && loaded?.recoveryLevel == item.recoveryLevel
        return Button {
            guard ride.data.stopped else { return }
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
