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
    var compact = false
    var openBattery: (() -> Void)?
    @State private var breathe = false

    private var t: ScooterTelemetry { data.telemetry }
    private var soc: ProvenancedValue<Double> { t.stateOfChargePercent.displayed(connected: data.connected) }
    private var awake: Bool? { data.connected ? t.isScooterAwake.live : nil }
    private var headlightOn: Bool { data.connected && t.isHeadlightOn.live == true }
    private var underglowActive: Bool { data.connected && awake == true && t.ambient.enabled.live == true }
    private var animate: Bool { !reduceMotion && motionEnabled }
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
            Image("e3pro_base")
                .resizable().scaledToFit()
                .opacity(headlightOn ? 0 : 1)
            Image("e3pro_headlight")
                .resizable().scaledToFit()
                .opacity(headlightOn ? 1 : 0)
            if data.connected, let rgb = illustrativeRGB {
                ZStack {
                    Image("e3pro_base").resizable().scaledToFit()
                    Image("e3pro_underglow").resizable().scaledToFit().blendMode(.difference)
                }
                .compositingGroup()
                .colorMultiply(P.underglow(rgb))
                .blendMode(.plusLighter)
                .opacity(underglowActive && animate ? (breathe ? 0.68 : 0.94) : 0.85)
                .transition(.opacity)
            }
        }
        .animation(animate ? DesignSystem.Motion.snappy : nil, value: headlightOn)
        .onAppear { updateBreathing() }
        .onChange(of: underglowActive) { updateBreathing() }
        .onChange(of: animate) { updateBreathing() }
        .compositingGroup()
        .opacity(awake == false ? 0.72 : 1)
        .animation(animate ? DesignSystem.Motion.snappy : nil, value: awake)
        .frame(height: compact || (width > 0 && width < DesignSystem.Dashboard.compactWidth)
            ? DesignSystem.Dashboard.heroHeight : DesignSystem.Dashboard.scooterHeight)
        .featheredEdges()
        .accessibilityHidden(true)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topLeading) {
            if let level = soc.value, !isAccessibilitySize {
                Button { openBattery?() } label: {
                    VStack(alignment: .leading, spacing: S.xs) {
                        HStack(spacing: S.xs) {
                            Image(systemName: "battery.\(min(100, max(0, Int((level / 25).rounded()) * 25)))percent")
                            if data.activeCharge != nil { Image(systemName: "bolt.fill") }
                        }
                        .foregroundStyle(soc.live == nil ? P.stale : (level <= 10 ? P.critical : (level <= 20 ? P.caution : P.regen)))
                        Text("\(level, format: .number.precision(.fractionLength(0)))%")
                            .font(F.reading)
                            .foregroundStyle(soc.provenance.tint)
                            .contentTransition(.numericText())
                            .animation(animate ? DesignSystem.Motion.numeric : nil, value: level.rounded())
                        if soc.provenance.isStale {
                            Text(soc.provenance.relativeStaleLabel())
                                .font(F.pill).foregroundStyle(P.staleText)
                        } else if case .estimated = soc.provenance {
                            Text(soc.provenance.hudLabel)
                                .font(F.pill).foregroundStyle(P.textSecondary)
                        }
                    }.gloveTapTarget()
                }.accessibilityLabel("Battery, \(Int(level.rounded())) percent, \(soc.provenance.label)")
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if awake == true, t.ambient.enabled.live == true, !isAccessibilitySize {
                // The artwork color is a stand-in; the scooter doesn't report the actual RGB.
                Label(activeEffect.map { t.underglow.live == nil ? "\($0.label) · preview colors" : $0.label } ?? "Deck on",
                      systemImage: "sparkles")
                    .font(F.pill).foregroundStyle(P.powerDrawAccent)
                    .transition(.opacity)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func updateBreathing() {
        if underglowActive && animate {
            withAnimation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true)) {
                breathe = true
            }
        } else {
            withAnimation(animate ? DesignSystem.Motion.snappy : nil) {
                breathe = false
            }
        }
    }
}
