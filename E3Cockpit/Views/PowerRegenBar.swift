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
            Text(watts.provenance.hudLabel)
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
    private var data: ParkedSnapshot { ride.data }

    var body: some View {
        let speed = data.telemetry.speedMPH.displayed(connected: data.connected)
        let mode = data.telemetry.rideMode.displayed(connected: data.connected)
        VStack(spacing: S.xs) {
            Spacer(minLength: 0)
            Text(speed.value.map { $0.formatted(.number.precision(.fractionLength(0))) } ?? "—")
                .font(DesignSystem.HUD.speed)
                .foregroundStyle(speed.provenance.isStale ? P.staleText : P.textPrimary)
            Text("MPH · \(speed.provenance.hudLabel)").foregroundStyle(speed.provenance.tint)
            Spacer(minLength: 0)
            PowerRegenBar(watts: ride.watts)
            Spacer(minLength: 0)
            Text("\(mode.value?.rawValue.uppercased() ?? "Mode") · \(mode.provenance.hudLabel)")
                .font(F.detail).foregroundStyle(mode.provenance.tint)
                .padding(S.sm).background(P.surface2, in: DesignSystem.Metrics.capsule)
            Spacer(minLength: 0)
            reserve
            thermal
            Spacer(minLength: 0)
        }
        .font(F.pill).lineLimit(1).minimumScaleFactor(DesignSystem.HUD.fit)
        .padding(S.sm).frame(maxHeight: .infinity)
        .background(P.surface1)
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
            Text(title).font(F.detail)
            Text(source.hudLabel).foregroundStyle(source.tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
