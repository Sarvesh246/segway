import SwiftUI

struct ParkedRangeDisclosure: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    let data: ParkedSnapshot
    let metric: Bool
    let animation: Animation?
    @State private var expanded = false

    private var factor: Double { metric ? 1.609344 : 1.0 }
    private var unit: String { metric ? "km" : "mi" }

    var body: some View {
        if data.connected, data.telemetry.isScooterAwake.live == true, let band = data.range.value {
            VStack(alignment: .leading, spacing: S.sm) {
                Button {
                    withAnimation(animation) { expanded.toggle() }
                } label: {
                    HStack(spacing: S.sm) {
                        Image(systemName: "gauge.with.dots.needle.33percent")
                            .foregroundStyle(P.powerDrawAccent)
                        Text("Estimated range")
                            .font(F.detail)
                            .foregroundStyle(P.textSecondary)
                        Spacer()
                        Text("\(band.realistic * factor, format: .number.precision(.fractionLength(1))) \(unit)")
                            .font(F.reading)
                            .foregroundStyle(data.range.provenance.tint)
                            .transaction { $0.animation = nil }
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(F.pill)
                            .foregroundStyle(P.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .gloveTapTarget()
                }
                .accessibilityLabel("Estimated range, \(band.realistic * factor, format: .number.precision(.fractionLength(1))) \(unit)")
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")

                if expanded {
                    HStack(spacing: S.md) {
                        bandColumn("Conservative", band.conservative)
                        bandColumn("Typical", band.realistic)
                        bandColumn("Optimistic", band.optimistic)
                    }
                    if let reserve = data.reserve.value {
                        Text("Reserve floor \(reserve, format: .number.precision(.fractionLength(0)))% · \(unit)")
                            .font(F.pill)
                            .foregroundStyle(P.textSecondary)
                            .transaction { $0.animation = nil }
                    }
                }
            }
            .padding(.horizontal, S.lg)
            .padding(.vertical, S.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(P.surface1, in: RoundedRectangle(cornerRadius: M.cardRadius))
        }
    }

    private func bandColumn(_ title: String, _ miles: Double) -> some View {
        VStack(alignment: .leading, spacing: S.xs) {
            Text(title).font(F.pill).foregroundStyle(P.textSecondary)
            Text("\(miles * factor, format: .number.precision(.fractionLength(1))) \(unit)")
                .font(F.detail.bold())
                .foregroundStyle(P.textPrimary)
                .transaction { $0.animation = nil }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
