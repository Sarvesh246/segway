import SwiftUI

struct AmbientEffectsSection: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    let ride: CockpitRide
    var applyDriveEffect: ((AmbientEffect) async -> AmbientWriteOutcome)?
    var applyAmbientEffect: ((AmbientEffect, RideMode) async -> AmbientWriteOutcome)? = nil
    var applyAmbientEnabled: ((Bool) async -> ControlWriteOutcome)? = nil
    var applyTailLightMode: ((TailLightMode) async -> ControlWriteOutcome)? = nil
    var cooldownRemaining: (() async -> TimeInterval)? = nil

    @State private var editing = false
    @State private var selectedMode: RideMode = .drive
    @State private var selectedEffect: AmbientEffect = .rainbow
    @State private var isApplying = false
    @State private var isTogglingMaster = false
    @State private var isTogglingTail = false
    @State private var outcome: AmbientWriteOutcome?
    @State private var controlNote: String?
    @State private var outcomeToken = 0
    @State private var selectionTick = 0
    @State private var debounceTask: Task<Void, Never>?
    @State private var waitSeconds = 0

    private var ambient: AmbientLighting { ride.data.telemetry.ambient }
    private var connected: Bool { ride.data.connected && ride.data.telemetry.isScooterAwake.live == true }
    private var masterOn: Bool { ambient.enabled.live == true }
    private var currentModeEffect: AmbientEffect? { ambient.effect(for: selectedMode).live }
    private var unchanged: Bool { currentModeEffect == selectedEffect }

    var body: some View {
        VStack(alignment: .leading, spacing: S.md) {
            HStack {
                Label("Lighting", systemImage: "sparkles").font(F.reading)
                Spacer()
                if connected, let on = ambient.enabled.live {
                    Text(on ? "On" : "Off").font(F.pill).foregroundStyle(on ? P.regen : P.textSecondary)
                }
            }
            if connected {
                if ambient.enabled.live != nil {
                    Toggle("Deck ambient lights", isOn: Binding(get: { masterOn }, set: { toggleMaster($0) }))
                        .tint(P.regen)
                        .disabled(!ride.data.stopped || isTogglingMaster || isApplying || applyAmbientEnabled == nil)
                } else {
                    Text("Reading deck lights…").font(F.pill).foregroundStyle(P.textSecondary)
                }
                if isTogglingMaster || isTogglingTail {
                    HStack(spacing: S.sm) {
                        ObsidianInlineProgressRing(size: 13)
                        Text("Updating lights…").font(F.pill).foregroundStyle(P.textSecondary)
                    }
                    .transition(.opacity)
                }
                if let controlNote { Text(controlNote).font(F.pill).foregroundStyle(P.textSecondary) }

                if ride.data.telemetry.tailLightMode.live != nil {
                    Picker("Tail light", selection: Binding<TailLightMode>(
                        get: { ride.data.telemetry.tailLightMode.live ?? .flashing },
                        set: { setTailLight($0) }
                    )) {
                        ForEach(TailLightMode.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!ride.data.stopped || isTogglingTail || applyTailLightMode == nil)
                }

                if masterOn {
                    Picker("Mode signature", selection: $selectedMode) {
                        ForEach(RideMode.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(isApplying || !ride.data.stopped)
                    .onChange(of: selectedMode) {
                        debounceTask?.cancel()
                        outcome = nil
                        editing = false
                        syncSelectionFromLive()
                    }

                    HStack(spacing: S.sm) {
                        ForEach(AmbientEffect.allCases, id: \.self) { effect in
                            effectSwatch(effect)
                        }
                    }

                    if waitSeconds > 0 {
                        Text("Next effect available in \(waitSeconds)s").font(F.pill).monospacedDigit()
                            .foregroundStyle(P.textSecondary)
                    }
                    if let message = outcomeMessage {
                        Text(message.text).font(F.pill).foregroundStyle(message.tint)
                    }
                }
            } else {
                Text("Lighting controls unlock when the scooter is on and connected.")
                    .font(F.pill).foregroundStyle(P.textSecondary)
            }
            Label("Headlight toggles via the handlebar power button.", systemImage: "headlight.high.beam")
                .font(F.pill).foregroundStyle(P.textSecondary)
        }
        .cockpitCard()
        .animation(DesignSystem.Motion.snappy, value: masterOn)
        .animation(DesignSystem.Motion.snappy, value: isTogglingMaster)
        .animation(DesignSystem.Motion.snappy, value: isTogglingTail)
        .cockpitHaptic(DesignSystem.Haptics.selection, trigger: outcomeToken)
        .cockpitHaptic(DesignSystem.Haptics.selection, trigger: selectionTick)
        .cockpitHaptic(DesignSystem.Haptics.selection, trigger: selectedMode)
        .onDisappear { if !isApplying { debounceTask?.cancel() } }
        .task(id: outcomeToken) {
            guard let cooldownRemaining else { return }
            repeat {
                let remaining = await cooldownRemaining()
                guard !Task.isCancelled else { return }
                waitSeconds = Int(ceil(remaining))
                if waitSeconds == 0 { return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            } while !Task.isCancelled
        }
        .onChange(of: ride.data.telemetry.rideMode.live, initial: true) { _, mode in
            if let mode, !editing && !isApplying { selectedMode = mode }
            if !editing { syncSelectionFromLive() }
        }
        .onChange(of: currentModeEffect) { if !editing { syncSelectionFromLive() } }
    }

    private func effectSwatch(_ effect: AmbientEffect) -> some View {
        let active = currentModeEffect != nil && selectedEffect == effect
        return Button {
            editing = true
            selectedEffect = effect
            outcome = nil
            scheduleApply(effect: effect, mode: selectedMode)
        } label: {
            VStack(spacing: S.xs) {
                Circle()
                    .fill(swatchColor(effect))
                    .frame(width: 24, height: 24)
                    .overlay(Circle().strokeBorder(active ? P.textPrimary : P.hairline, lineWidth: active ? 2 : 1))
                Text(effect.label).font(F.pill).lineLimit(1)
            }
            .frame(maxWidth: .infinity).gloveTapTarget()
            .background(active ? P.surface2 : P.canvas.opacity(0.4), in: RoundedRectangle(cornerRadius: M.controlRadius))
        }
        .buttonStyle(.cockpitPress)
        .disabled(isApplying || waitSeconds > 0 || currentModeEffect == nil || !ride.data.stopped)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func swatchColor(_ effect: AmbientEffect) -> Color {
        switch effect {
        case .breathing: P.powerDrawAccent
        case .flowing: P.regen
        case .rainbow: P.powerDraw
        }
    }

    private var outcomeMessage: (text: String, tint: Color)? {
        switch outcome {
        case .confirmed(let effect, _): ("\(selectedMode.rawValue.capitalized) lights set to \(effect.label).", P.regen)
        case .skippedUnchanged: ("Already set to \(selectedEffect.label).", P.textSecondary)
        case .skippedCooldown(let seconds): ("Lights can change again in \(Int(ceil(seconds)))s.", P.textSecondary)
        case .skippedDuplicate: ("Update already in progress.", P.caution)
        case .blockedMovingOrStaleSpeed: ("Park at 0 mph before changing lights.", P.caution)
        case .blockedDisconnected: ("Connect to your E3 Pro first.", P.textSecondary)
        case .blockedMasterDisabled: ("Turn on deck ambient lights first.", P.caution)
        case .writeFailed: ("Couldn't update lights. Try again.", P.critical)
        case .readbackMismatch(let observed): ("Scooter reported \(observed?.label ?? "unchanged").", P.caution)
        case nil: nil
        }
    }

    private func syncSelectionFromLive() {
        if let live = ambient.effect(for: selectedMode).live { selectedEffect = live }
    }

    private func toggleMaster(_ enabled: Bool) {
        guard let applyAmbientEnabled, !isTogglingMaster else { return }
        selectionTick += 1
        isTogglingMaster = true
        Task {
            let res = await applyAmbientEnabled(enabled)
            isTogglingMaster = false
            controlNote = feedback(res, name: "Deck lights")
            outcomeToken += 1
        }
    }

    private func setTailLight(_ mode: TailLightMode) {
        guard let applyTailLightMode, !isTogglingTail else { return }
        selectionTick += 1
        isTogglingTail = true
        Task {
            let res = await applyTailLightMode(mode)
            isTogglingTail = false
            controlNote = feedback(res, name: "Tail light")
        }
    }

    private func feedback(_ result: ControlWriteOutcome, name: String) -> String {
        switch result {
        case .confirmed(let state, _): "\(name) · \(state)"
        case .readbackMismatch(let message), .sent(let message, _): message
        case .blockedMovingOrStaleSpeed: "Wait until the scooter reports zero speed."
        case .blockedDisconnected: "Reconnect to adjust lights."
        case .skippedDuplicate: "Another change is in progress."
        case .writeFailed: "Couldn’t update the lights. Try again."
        }
    }

    private func scheduleApply(effect: AmbientEffect, mode: RideMode) {
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, selectedMode == mode, connected, masterOn, ride.data.stopped else { return }
            await apply(effect: effect, mode: mode)
        }
    }

    private func apply(effect: AmbientEffect, mode: RideMode) async {
        guard !isApplying else { return }
        isApplying = true
        let result: AmbientWriteOutcome
        if let applyAmbientEffect {
            result = await applyAmbientEffect(effect, mode)
        } else if mode == .drive, let applyDriveEffect {
            result = await applyDriveEffect(effect)
        } else {
            result = .blockedDisconnected
        }
        switch result {
        case .confirmed, .skippedUnchanged:
            UserDefaults.standard.set(Int(effect.rawValue), forKey: "ambient.paired.\(mode.rawValue)")
        default: break
        }
        isApplying = false
        editing = false
        syncSelectionFromLive()
        outcome = result
        outcomeToken += 1
    }
}
