import SwiftUI

struct AmbientEffectsSection: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    let ride: CockpitRide
    var applyDriveEffect: ((AmbientEffect) async -> AmbientWriteOutcome)?
    var cooldownRemaining: (() async -> TimeInterval)?

    @State private var selectedEffect: AmbientEffect = .rainbow
    @State private var initializedSelection = false
    @State private var isApplying = false
    @State private var remainingCooldown: TimeInterval = 0
    @State private var outcome: AmbientWriteOutcome?
    @State private var outcomeToken = 0

    private var ambient: AmbientLighting { ride.data.telemetry.ambient }
    private var connected: Bool { ride.data.connected }
    private var masterOn: Bool { ambient.enabled.live == true }
    private var unchanged: Bool { ambient.drive.live == selectedEffect }

    private var canApply: Bool {
        connected && ride.data.stopped && masterOn && !isApplying &&
            remainingCooldown <= 0 && !unchanged && applyDriveEffect != nil
    }

    var body: some View {
        Section("Ambient lighting") {
            LabeledContent("Master status") {
                TelemetryReadout(reading: ambient.enabled.displayed(connected: connected), font: F.detail) {
                    Text($0 ? "On" : "Off")
                }
            }
            LabeledContent("Eco") {
                TelemetryReadout(reading: ambient.eco.displayed(connected: connected), font: F.detail) {
                    Text($0.label)
                }
            }
            LabeledContent("Drive") {
                TelemetryReadout(reading: ambient.drive.displayed(connected: connected), font: F.detail) {
                    Text($0.label)
                }
            }
            LabeledContent("Sport") {
                TelemetryReadout(reading: ambient.sport.displayed(connected: connected), font: F.detail) {
                    Text($0.label)
                }
            }
            LabeledContent("Tail light") {
                TelemetryReadout(reading: ride.data.telemetry.tailLightMode.displayed(connected: connected), font: F.detail) {
                    Text($0.label)
                }
            }
            LabeledContent("Guard mode") {
                TelemetryReadout(reading: ride.data.telemetry.guardModeEnabled.displayed(connected: connected), font: F.detail) {
                    Text($0 ? "On" : "Off")
                }
            }
            Picker("Drive effect", selection: $selectedEffect) {
                ForEach(AmbientEffect.allCases, id: \.self) { effect in
                    Text(effect.label).tag(effect)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Drive ambient effect")

            Button {
                apply()
            } label: {
                HStack(spacing: S.sm) {
                    if isApplying { ProgressView().tint(P.canvas) }
                    Text(buttonTitle)
                        .font(F.detail)
                }
                .frame(maxWidth: .infinity)
                .gloveTapTarget()
                .foregroundStyle(canApply ? P.canvas : P.textSecondary)
                .background(canApply ? P.powerDraw : P.surface2, in: RoundedRectangle(cornerRadius: M.controlRadius))
            }
            .buttonStyle(.plain)
            .disabled(!canApply)
            .accessibilityHint("Writes the selected effect to Drive mode and verifies via Bluetooth readback.")

            if let message = outcomeMessage {
                Text(message.text)
                    .font(F.pill)
                    .foregroundStyle(message.tint)
                    .accessibilityLabel(message.text)
            }
            Text("Only Drive ambient writes are verified on E3 Pro. Eco, Sport, and master switch are read-only.")
                .drawerNote()
        }
        .drawerRows()
        .cockpitHaptic(trigger: outcomeToken)
        .onAppear { syncSelectionFromLive() }
        .onChange(of: ambient.drive.live) { _, _ in syncSelectionFromLive() }
        .task(id: outcomeToken) { await refreshCooldownLoop() }
    }

    private var buttonTitle: String {
        if isApplying { return "Applying & verifying…" }
        if remainingCooldown > 0 {
            return "Cooldown · \(Int(ceil(remainingCooldown)))s"
        }
        if !connected { return "Connect scooter to apply" }
        if !ride.data.stopped { return "Park at 0 mph to apply" }
        if !masterOn { return "Ambient off on scooter" }
        if unchanged { return "Drive already \(selectedEffect.label)" }
        return "Apply to Drive"
    }

    private var outcomeMessage: (text: String, tint: Color)? {
        switch outcome {
        case .confirmed(let effect, _):
            ("Confirmed \(effect.label) on Drive via readback.", P.regen)
        case .skippedUnchanged:
            ("Drive is already \(selectedEffect.label).", P.textSecondary)
        case .skippedCooldown(let seconds):
            ("Wait \(Int(ceil(seconds)))s before another lighting write.", P.caution)
        case .skippedDuplicate:
            ("A lighting write is already in progress.", P.caution)
        case .blockedMovingOrStaleSpeed:
            ("Park at a confirmed 0 mph before changing lights.", P.caution)
        case .blockedDisconnected:
            ("Connect to your E3 Pro to apply lighting effects.", P.textSecondary)
        case .blockedMasterDisabled:
            ("Enable ambient lighting in Segway Mobility first.", P.caution)
        case .writeFailed:
            ("Bluetooth write failed. Cooldown active for 30s.", P.critical)
        case .readbackMismatch(let observed):
            ("Readback reported \(observed?.label ?? "unknown") instead of \(selectedEffect.label).", P.critical)
        case nil:
            nil
        }
    }

    private func syncSelectionFromLive() {
        guard !initializedSelection, let live = ambient.drive.live else { return }
        selectedEffect = live
        initializedSelection = true
    }

    private func apply() {
        guard let applyDriveEffect, !isApplying else { return }
        isApplying = true
        let target = selectedEffect
        Task {
            let result = await applyDriveEffect(target)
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
