import SwiftUI

struct RideSummary: Identifiable, Sendable {
    let id: UUID
    let startedAt: Date
    let endedAt: Date
    let distanceMiles: ProvenancedValue<Double>
    let startSoCPercent: ProvenancedValue<Double>
    let endSoCPercent: ProvenancedValue<Double>
    let energyWh: ProvenancedValue<Double>
    let comparison: RideComparison
    /// GPS fixes from the ride, for the thumbnail. Not persisted.
    var route: [GeoCoordinate] = []

    var durationSeconds: TimeInterval { max(0, endedAt.timeIntervalSince(startedAt)) }

    var efficiencyWhPerMile: ProvenancedValue<Double> {
        guard let miles = distanceMiles.value, miles > 0, miles.isFinite,
              let wh = energyWh.value, wh >= 0, wh.isFinite else {
            return .unavailable(reason: "Needs measured distance and energy")
        }
        switch (distanceMiles.provenance, energyWh.provenance) {
        case (.measured(let date), .measured):
            return .measured(wh / miles, at: date)
        case (.measured, .estimated(let conf, let count)), (.estimated(let conf, let count), .measured):
            return .estimated(wh / miles, confidence: conf, sampleCount: count)
        case (.estimated(let c1, let n1), .estimated(let c2, let n2)):
            return .estimated(wh / miles, confidence: min(c1, c2), sampleCount: min(n1, n2))
        default:
            return .unavailable(reason: "Incomplete energy data")
        }
    }
}

struct RideSummarySheet: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    let summary: RideSummary
    @Environment(\.dismiss) private var dismiss
    @AppStorage("controls.metric") private var metric = false

    private var factor: Double { metric ? 1.609344 : 1.0 }
    private var distanceUnit: String { metric ? "km" : "mi" }
    private var efficiencyUnit: String { metric ? "Wh/km" : "Wh/mi" }

    private var durationText: String {
        let total = Int(summary.durationSeconds.rounded())
        let mins = total / 60
        let secs = total % 60
        if mins >= 60 {
            return "\(mins / 60)h \(mins % 60)m"
        }
        return mins > 0 ? "\(mins)m \(secs)s" : "\(secs)s"
    }

    private var batteryText: String {
        if let start = summary.startSoCPercent.value, let end = summary.endSoCPercent.value {
            return "\(Int(start.rounded()))% → \(Int(end.rounded()))%"
        }
        if let end = summary.endSoCPercent.value {
            return "Ended at \(Int(end.rounded()))%"
        }
        return "—"
    }

    private var socDelta: ProvenancedValue<Double> { summary.comparison.delta(.charge) }
    private var etaDelta: ProvenancedValue<Double> { summary.comparison.delta(.arrival) }

    var body: some View {
        NavigationStack {
            ScrollView {
            VStack(spacing: S.lg) {
                if summary.route.count > 1 {
                    RideMap(camera: .init(target: summary.route[0], tilt: 0), tracking: false,
                            layers: .init(segments: [.init(points: summary.route,
                                                          gradePercent: .unavailable(reason: "No elevation profile"))]),
                            interactive: false, fitPins: true)
                        .allowsHitTesting(false)
                        .frame(height: DesignSystem.Dashboard.heroHeight)
                        .clipShape(RoundedRectangle(cornerRadius: M.cardRadius, style: .continuous))
                        .accessibilityLabel("Map of this ride")
                }

                headline

                HStack(alignment: .top, spacing: S.sm) {
                    statTile("Duration", icon: "clock", value: durationText, source: nil)
                    statTile("Battery", icon: "battery.75percent", value: batteryText, source: summary.endSoCPercent.provenance)
                    statTile("Efficiency", icon: "bolt.fill", value: efficiencyValue,
                             source: summary.efficiencyWhPerMile.provenance)
                }

                if let badge = comparisonBadge {
                    HStack(spacing: S.sm) {
                        Image(systemName: badge.icon)
                            .foregroundStyle(badge.tint)
                        Text(badge.text)
                            .font(F.detail)
                            .foregroundStyle(P.textPrimary)
                        Spacer()
                    }
                    .padding(S.md)
                    .background(P.surface1, in: RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous)
                            .strokeBorder(P.hairline, lineWidth: M.hairlineWidth)
                    )
                }

                Button { dismiss() } label: {
                    Text("Done")
                        .font(F.detail.bold())
                        .frame(maxWidth: .infinity)
                        .gloveTapTarget()
                        .foregroundStyle(P.canvas)
                        .background(P.powerDraw, in: M.capsule)
                }
                .buttonStyle(.cockpitPress)
            }
            .padding(S.lg)
            }
            .background(P.canvas.ignoresSafeArea())
            .foregroundStyle(P.textPrimary)
            .monospacedDigit()
            .navigationTitle("Ride Summary")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
        }
        .presentationDetents([.large])
        .obsidianSheetChrome()
    }

    /// Distance is the number riders look for, so it gets the room.
    private var headline: some View {
        VStack(spacing: S.xs) {
            HStack(alignment: .firstTextBaseline, spacing: S.xs) {
                Text(summary.distanceMiles.value.map {
                    ($0 * factor).formatted(.number.precision(.fractionLength(2)))
                } ?? "—")
                    .font(DesignSystem.HUD.compactSpeed)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(distanceUnit).font(F.reading).foregroundStyle(P.textSecondary)
            }
            ProvenancePill(source: summary.distanceMiles.provenance)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var efficiencyValue: String {
        guard let whPerMile = summary.efficiencyWhPerMile.value else { return "—" }
        let val = metric ? whPerMile / 1.609344 : whPerMile
        return val.formatted(.number.precision(.fractionLength(1))) + " " + efficiencyUnit
    }

    private var comparisonBadge: (icon: String, text: String, tint: Color)? {
        if let soc = socDelta.value {
            let absDiff = abs(soc)
            let label = absDiff < 1
                ? "Predicted charge spot-on"
                : String(format: "Arrived with %.0f%% %@ battery than predicted", absDiff, soc < 0 ? "less" : "more")
            return (absDiff <= 3 ? "checkmark.seal.fill" : "chart.line.uptrend.xyaxis", label, absDiff <= 3 ? P.regen : P.powerDrawAccent)
        }
        if let eta = etaDelta.value {
            let absMin = abs(eta)
            let label = absMin < 1
                ? "Arrived right on schedule"
                : String(format: "Arrived %.0f min %@ than predicted", absMin, eta > 0 ? "later" : "earlier")
            return (absMin <= 2 ? "checkmark.seal.fill" : "clock", label, absMin <= 2 ? P.regen : P.powerDrawAccent)
        }
        return nil
    }

    private func statTile(_ title: String, icon: String, value: String, source: DataProvenance?) -> some View {
        VStack(alignment: .leading, spacing: S.xs) {
            Label(title, systemImage: icon)
                .font(F.pill)
                .foregroundStyle(P.textSecondary)
                .lineLimit(1)
            Text(value)
                .font(F.reading)
                .foregroundStyle(P.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if let source { ProvenancePill(source: source) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(S.md)
        .cardSurface(M.controlRadius)
        .accessibilityElement(children: .combine)
    }
}
