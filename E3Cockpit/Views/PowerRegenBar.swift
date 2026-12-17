import SwiftUI

/// Signed watts normalized by the adapter. Draw grows right and recovery grows left.
struct PowerRegenBar: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias H = DesignSystem.HUD
    let watts: ProvenancedValue<Double>

    var body: some View {
        let value = watts.value.flatMap { $0.isFinite ? $0 : nil }
        let draw = (value ?? 0) >= 0
        let color = watts.provenance.isStale ? P.staleText : (draw ? P.powerDraw : P.regen)
        VStack(spacing: S.xs) {
            Text(value.map { $0.formatted(.number.precision(.fractionLength(0))) + " W" } ?? "— W")
                .telemetryFont().foregroundStyle(color)
            GeometryReader { proxy in
                let half = proxy.size.width / 2
                let width = half * CGFloat(min(abs(value ?? 0) / H.gaugeLimitWatts, 1))
                ZStack {
                    DesignSystem.Metrics.capsule.fill(P.surface2)
                    Rectangle().fill(color).frame(width: width)
                        .offset(x: (draw ? width : -width) / 2)
                    Rectangle().fill(P.textPrimary).frame(width: H.centerWidth)
                }
                .clipShape(DesignSystem.Metrics.capsule)
            }
            .frame(height: S.md)
            Text((value == nil ? "" : draw ? "Draw · " : "Regen · ") + watts.provenance.hudLabel)
                .font(DesignSystem.Typography.pill).foregroundStyle(watts.provenance.tint)
        }
        .accessibilityElement(children: .combine)
    }
}

struct CockpitInstruments: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    let ride: CockpitRide
    let expanded: Bool
    private var data: ParkedSnapshot { ride.data }

    var body: some View {
        let speed = data.telemetry.speedMPH.displayed(connected: data.connected)
        let mode = data.telemetry.modeLabel.displayed(connected: data.connected)
        let charge = data.telemetry.stateOfChargePercent.displayed(connected: data.connected)
        let layout = expanded ? AnyLayout(VStackLayout(spacing: S.sm)) : AnyLayout(HStackLayout(spacing: S.md))
        layout {
            SpeedInstrument(speed: speed, expanded: expanded)
            VStack(alignment: .leading, spacing: S.sm) {
                let row = expanded ? AnyLayout(HStackLayout(spacing: S.sm)) : AnyLayout(VStackLayout(alignment: .leading, spacing: S.xs))
                row {
                    if let percent = charge.value {
                        Label("\(percent, format: .number.precision(.fractionLength(0)))% · \(charge.provenance.hudLabel)",
                              systemImage: "battery.75percent").font(F.detail).foregroundStyle(charge.provenance.tint)
                    }
                    if expanded { Spacer(minLength: 0) }
                    if let modeName = mode.value {
                        Text("\(modeName.capitalized) · \(mode.provenance.hudLabel)").foregroundStyle(mode.provenance.tint)
                    }
                }
                if ride.watts.value != nil { PowerRegenBar(watts: ride.watts) }
                row {
                    if data.reserve.value != nil { reserve }
                    if ride.thermal.value != nil { thermal }
                }
                if charge.value == nil && mode.value == nil && ride.watts.value == nil {
                    Label(data.connected ? "Awaiting telemetry" : "Telemetry offline", systemImage: "antenna.radiowaves.left.and.right")
                        .font(F.detail).foregroundStyle(P.textSecondary)
                }
            }
            .font(F.pill).lineLimit(1).minimumScaleFactor(DesignSystem.HUD.guidanceFit)
            .frame(maxWidth: .infinity, alignment: expanded ? .center : .leading)
        }
        .monospacedDigit()
        .frame(maxHeight: expanded ? .infinity : nil)
        .cockpitCard()
    }

    @ViewBuilder private var reserve: some View {
        let charge = data.telemetry.stateOfChargePercent.displayed(connected: data.connected)
        let floor = data.reserve
        if let soc = charge.value, let threshold = floor.value,
           !charge.provenance.isStale, !floor.provenance.isStale {
            let low = soc <= threshold
            let source = charge.live == nil ? charge.provenance : floor.provenance
            indicator(low ? "Low reserve" : "Reserve OK", low ? P.critical : P.regen, source)
        } else {
            indicator("Reserve", P.stale, charge.value == nil || charge.provenance.isStale
                      ? charge.provenance : floor.provenance)
        }
    }

    private var thermal: some View {
        let heat = ride.thermal.displayed(connected: data.connected)
        let tint: Color = switch heat.value {
        case .hot: P.critical
        case .warm: P.caution
        case .normal: P.regen
        case nil: P.stale
        }
        return indicator("Heat \(heat.value?.rawValue ?? "—")",
                         heat.provenance.isStale ? P.stale : tint, heat.provenance)
    }

    private func indicator(_ title: String, _ color: Color, _ source: DataProvenance) -> some View {
        HStack(spacing: S.xs) {
            Circle().fill(color).frame(width: S.md, height: S.md)
            Text(title).font(F.detail).foregroundStyle(source.isStale ? P.staleText : P.textPrimary)
            Text(source.hudLabel).foregroundStyle(source.tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct SpeedInstrument: View {
    private typealias P = DesignSystem.Palette
    private typealias H = DesignSystem.HUD
    @AppStorage("controls.metric") private var metric = false
    let speed: ProvenancedValue<Double>
    let expanded: Bool

    var body: some View {
        let reading = speed.map { metric ? $0 * 1.609344 : $0 }
        ZStack {
            if expanded {
                let stroke = StrokeStyle(lineWidth: DesignSystem.Spacing.sm, lineCap: .round)
                ZStack {
                    Circle().trim(from: 0, to: H.arcFraction).stroke(P.surface2, style: stroke)
                    if let value = speed.value, value.isFinite, value > 0 {
                        Circle().trim(from: 0, to: H.arcFraction * CGFloat(min(1, value / H.speedScaleMPH)))
                            .stroke(speed.provenance.isStale ? P.stale : P.powerDrawAccent, style: stroke)
                    }
                }
                .rotationEffect(.degrees(135))
                .padding(DesignSystem.Spacing.sm)
                .accessibilityHidden(true)
            }
            VStack(spacing: DesignSystem.Spacing.xs) {
                ZStack(alignment: .trailing) {
                    Text("88").hidden().accessibilityHidden(true)
                    Text(reading.value.map { $0.formatted(.number.precision(.fractionLength(0))) } ?? "—")
                }
                    .font(H.compactSpeed).monospacedDigit()
                    .foregroundStyle(speed.provenance.isStale ? P.staleText : P.textPrimary)
                Text((metric ? "KM/H" : "MPH") + " · " + speed.provenance.hudLabel)
                    .font(DesignSystem.Typography.pill)
                    .foregroundStyle(speed.provenance.tint)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
