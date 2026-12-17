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
    var cooldownRemaining: (() async -> TimeInterval)?

    @State private var selectedMode: RideMode = .drive
    @State private var selectedEffect: AmbientEffect = .rainbow
    @State private var isApplying = false
    @State private var isTogglingMaster = false
    @State private var isTogglingTail = false
    @State private var remainingCooldown: TimeInterval = 0
    @State private var outcome: AmbientWriteOutcome?
    @State private var controlNote: String?
    @State private var outcomeToken = 0

    private var ambient: AmbientLighting { ride.data.telemetry.ambient }
    private var connected: Bool { ride.data.connected }
    private var masterOn: Bool { ambient.enabled.live == true }
    private var currentModeEffect: AmbientEffect? { ambient.effect(for: selectedMode).live }
    private var unchanged: Bool { currentModeEffect == selectedEffect }

    private var canApply: Bool {
        let handlerAvailable = applyAmbientEffect != nil || (selectedMode == .drive && applyDriveEffect != nil)
        return connected && ride.data.stopped && masterOn && !isApplying &&
            remainingCooldown <= 0 && !unchanged && handlerAvailable
    }

    var body: some View {
        Section("Lights & Effects") {
            if connected {
                Toggle("Deck ambient lights", isOn: Binding(
                    get: { masterOn },
                    set: { toggleMaster($0) }
                ))
                .disabled(!ride.data.stopped || isTogglingMaster || applyAmbientEnabled == nil)

                Picker("Tail light", selection: Binding<TailLightMode>(
                    get: { ride.data.telemetry.tailLightMode.live ?? .flashing },
                    set: { setTailLight($0) }
                )) {
                    ForEach(TailLightMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .disabled(!ride.data.stopped || isTogglingTail || applyTailLightMode == nil)

                Picker("Mode light", selection: $selectedMode) {
                    ForEach(RideMode.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: selectedMode) { _, mode in
                    if let live = ambient.effect(for: mode).live { selectedEffect = live }
                }

                Picker("Effect", selection: $selectedEffect) {
                    ForEach(AmbientEffect.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(!masterOn)

                Button { apply() } label: {
                    HStack(spacing: S.sm) {
                        if isApplying { ProgressView().tint(P.canvas) }
                        Text(buttonTitle).font(F.detail)
                    }
                    .frame(maxWidth: .infinity).gloveTapTarget()
                    .foregroundStyle(canApply ? P.canvas : P.textSecondary)
                    .background(canApply ? P.powerDraw : P.surface2, in: RoundedRectangle(cornerRadius: M.controlRadius))
                }
                .buttonStyle(.plain)
                .disabled(!canApply)

                if let message = outcomeMessage {
                    Text(message.text).font(F.pill).foregroundStyle(message.tint)
                } else if let controlNote {
                    Text(controlNote).drawerNote()
                }
            } else {
                Text("Connect your scooter while parked to customize ambient effects and tail light behavior.").drawerNote()
            }
        }
        .drawerRows()
        .cockpitHaptic(trigger: outcomeToken)
        .onAppear { syncSelectionFromLive() }
        .onChange(of: ambient.drive.live) { _, _ in syncSelectionFromLive() }
        .task(id: outcomeToken) { await refreshCooldownLoop() }
    }

    private var buttonTitle: String {
        if isApplying { return "Applying…" }
        if remainingCooldown > 0 { return "Wait \(Int(ceil(remainingCooldown)))s" }
        if !ride.data.stopped { return "Park at 0 mph to apply" }
        if !masterOn { return "Turn on deck lights above" }
        if unchanged { return "\(selectedMode.rawValue.capitalized) is \(selectedEffect.label)" }
        return "Set \(selectedMode.rawValue.capitalized) to \(selectedEffect.label)"
    }

    private var outcomeMessage: (text: String, tint: Color)? {
        switch outcome {
        case .confirmed(let effect, _): ("\(selectedMode.rawValue.capitalized) lights set to \(effect.label).", P.regen)
        case .skippedUnchanged: ("Already set to \(selectedEffect.label).", P.textSecondary)
        case .skippedCooldown(let seconds): ("Wait \(Int(ceil(seconds)))s before changing lights again.", P.caution)
        case .skippedDuplicate: ("Update already in progress.", P.caution)
        case .blockedMovingOrStaleSpeed: ("Park at 0 mph before changing lights.", P.caution)
        case .blockedDisconnected: ("Connect to your E3 Pro first.", P.textSecondary)
        case .blockedMasterDisabled: ("Turn on deck ambient lights first.", P.caution)
        case .writeFailed: ("Couldn't update lights. Try again in 30s.", P.critical)
        case .readbackMismatch(let observed): ("Scooter reported \(observed?.label ?? "unchanged").", P.caution)
        case nil: nil
        }
    }

    private func syncSelectionFromLive() {
        if let live = ambient.effect(for: selectedMode).live { selectedEffect = live }
    }

    private func toggleMaster(_ enabled: Bool) {
        guard let applyAmbientEnabled, !isTogglingMaster else { return }
        isTogglingMaster = true
        Task {
            let res = await applyAmbientEnabled(enabled)
            isTogglingMaster = false
            if case .readbackMismatch(let msg) = res { controlNote = msg }
            else if case .confirmed(let state, _) = res { controlNote = "Deck lights \(state)." }
            outcomeToken += 1
        }
    }

    private func setTailLight(_ mode: TailLightMode) {
        guard let applyTailLightMode, !isTogglingTail else { return }
        isTogglingTail = true
        Task {
            let res = await applyTailLightMode(mode)
            isTogglingTail = false
            if case .confirmed(let label, _) = res { controlNote = "Tail light: \(label)." }
            else if case .readbackMismatch(let msg) = res { controlNote = msg }
        }
    }

    private func apply() {
        guard !isApplying else { return }
        isApplying = true
        let target = selectedEffect
        let mode = selectedMode
        Task {
            let result: AmbientWriteOutcome
            if let applyAmbientEffect {
                result = await applyAmbientEffect(target, mode)
            } else if mode == .drive, let applyDriveEffect {
                result = await applyDriveEffect(target)
            } else {
                result = .blockedDisconnected
            }
            isApplying = false
            outcome = result
            outcomeToken += 1
        }
    }

    private func refreshCooldownLoop() async {
        guard let cooldownRemaining else { return }
        remainingCooldown = await cooldownRemaining()
        while remainingCooldown > 0 && !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            remainingCooldown = await cooldownRemaining()
        }
    }
}
