import SwiftUI

struct ParkedScooterHero: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing

    let data: ParkedSnapshot
    let width: CGFloat
    let reduceMotion: Bool
    let motionEnabled: Bool
    let isAccessibilitySize: Bool
    var openBattery: (() -> Void)?

    private var t: ScooterTelemetry { data.telemetry }
    private var soc: ProvenancedValue<Double> { t.stateOfChargePercent.displayed(connected: data.connected) }
    private var awake: Bool? { data.connected ? t.isScooterAwake.live : nil }
    private var activeEffect: AmbientEffect? {
        guard awake == true, t.ambient.enabled.live == true else { return nil }
        return t.rideMode.live.flatMap { t.ambient.effect(for: $0).live }
    }

    private var illustrativeRGB: RGBUnderglow? {
        if let live = t.underglow.live { return live }
        guard let effect = activeEffect else { return nil }
        switch effect {
        case .breathing: return RGBUnderglow(red: 96, green: 165, blue: 250)
        case .flowing: return RGBUnderglow(red: 52, green: 211, blue: 153)
        case .rainbow: return RGBUnderglow(red: 167, green: 139, blue: 250)
        }
    }

    var body: some View {
        ZStack {
            Image(t.isHeadlightOn.live == true && data.connected ? "e3pro_headlight" : "e3pro_base")
                .resizable().scaledToFit()
            if data.connected, let rgb = illustrativeRGB {
                ZStack {
                    Image("e3pro_base").resizable().scaledToFit()
                    Image("e3pro_underglow").resizable().scaledToFit().blendMode(.difference)
                }
                .compositingGroup()
                .colorMultiply(P.underglow(rgb))
                .blendMode(.plusLighter)
                .opacity(activeEffect == .breathing && !reduceMotion && motionEnabled ? 0.92 : 0.85)
            }
        }
        .compositingGroup()
        .opacity(awake == false ? 0.72 : 1)
        .frame(height: width > 0 && width < DesignSystem.Dashboard.compactWidth
            ? DesignSystem.Dashboard.heroHeight : DesignSystem.Dashboard.scooterHeight)
        .featheredEdges()
        .accessibilityHidden(true)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topLeading) {
            if let level = soc.value, !isAccessibilitySize {
                Button { openBattery?() } label: {
                    VStack(alignment: .leading, spacing: S.xs) {
                        Image(systemName: data.activeCharge == nil ? "battery.\(Int((level / 25).rounded()) * 25)percent" : "battery.100percent.bolt")
                            .foregroundStyle(soc.live == nil ? P.stale : P.regen)
                        Text("\(level, format: .number.precision(.fractionLength(0)))%").font(F.reading)
                            .foregroundStyle(soc.provenance.tint)
                        Text(soc.provenance.hudLabel).font(F.pill).foregroundStyle(soc.provenance.isStale ? P.staleText : P.textSecondary)
                    }.gloveTapTarget()
                }.accessibilityLabel("Battery, \(Int(level)) percent, \(soc.provenance.hudLabel)")
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if awake == true, t.ambient.enabled.live == true, !isAccessibilitySize {
                Label(activeEffect?.label ?? "Deck on", systemImage: "sparkles")
                    .font(F.pill).foregroundStyle(P.powerDrawAccent)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
