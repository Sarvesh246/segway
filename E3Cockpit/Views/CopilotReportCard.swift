import Charts
import SwiftUI

/// The full scooter report: the two numbers that matter first, then everything else in tiles.
struct CopilotReportCard: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics

    let report: CopilotScooterReport
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: S.lg) {
            headline
            chips
            ForEach(report.sections) { section in
                VStack(alignment: .leading, spacing: S.sm) {
                    Label(section.title, systemImage: section.icon)
                        .font(F.pill).foregroundStyle(P.textSecondary)
                    LazyVGrid(columns: columns, spacing: S.sm) {
                        ForEach(section.rows) { tile($0) }
                    }
                }
            }
            if report.cellVolts.count > 1 { cells }
        }
        .cockpitCard()
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: S.sm), count: typeSize.isAccessibilitySize ? 1 : 2)
    }

    private var headline: some View {
        VStack(alignment: .leading, spacing: S.sm) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Battery").font(F.pill).foregroundStyle(P.textSecondary)
                    Text(report.battery.value.map { "\(Int($0.rounded()))%" } ?? "—")
                        .font(F.instrument)
                        .foregroundStyle(report.battery.provenance.isStale ? P.staleText : P.textPrimary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    Text("Typical range").font(F.pill).foregroundStyle(P.textSecondary)
                    Text(report.range.value.map {
                        "\($0.formatted(.number.precision(.fractionLength(1)))) \(report.rangeUnit)"
                    } ?? "—")
                    .font(F.instrument)
                }
            }
            if let level = report.battery.value {
                ProgressView(value: min(max(level, 0), 100), total: 100)
                    .tint(level <= 20 ? P.caution : P.regen)
            }
            ProvenancePill(source: report.battery.provenance)
        }
        .accessibilityElement(children: .combine)
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: S.xs) {
                ForEach(report.chips, id: \.self) { chip in
                    Text(chip).font(F.pill)
                        .padding(.horizontal, S.sm).padding(.vertical, S.xs)
                        .background(P.surface2, in: M.capsule)
                }
            }
        }
    }

    private func tile(_ reading: CopilotReading) -> some View {
        VStack(alignment: .leading, spacing: S.xs) {
            Label(reading.label, systemImage: reading.icon)
                .font(F.pill).foregroundStyle(P.textSecondary).lineLimit(1).minimumScaleFactor(0.8)
            Text(reading.value.value ?? "—")
                .font(F.detail.bold())
                .foregroundStyle(reading.value.value == nil ? P.textTertiary
                    : reading.value.provenance.isStale ? P.staleText : P.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(S.sm)
        .background(P.canvas.opacity(0.55), in: RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var cells: some View {
        let floor = (report.cellVolts.min() ?? 0) - 0.02
        let ceiling = (report.cellVolts.max() ?? 1) + 0.01
        return VStack(alignment: .leading, spacing: S.sm) {
            Label("Cell groups", systemImage: "square.grid.3x3").font(F.pill).foregroundStyle(P.textSecondary)
            Chart(report.cellVolts.indices, id: \.self) { index in
                BarMark(x: .value("Group", String(index + 1)),
                        yStart: .value("Floor", floor), yEnd: .value("Volts", report.cellVolts[index]))
                    .foregroundStyle(P.powerDrawAccent)
                    .cornerRadius(S.xs)
            }
            .chartYScale(domain: floor...ceiling)
            .drawerPlot(height: DesignSystem.Metrics.minimumTouchTarget * 2)
            .accessibilityLabel("Cell group voltages")
        }
    }
}
