import SwiftUI

struct ExploreBubblePill: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics

    @Binding var mode: ReachMode
    let radiusMiles: Double?
    let metric: Bool

    var body: some View {
        Button {
            mode = (mode == .roundTrip) ? .oneWay : .roundTrip
        } label: {
            HStack(spacing: S.xs) {
                Image(systemName: mode == .roundTrip ? "arrow.uturn.left.circle.fill" : "arrow.up.right.circle.fill")
                    .foregroundStyle(P.powerDrawAccent)
                Text(mode == .roundTrip ? "Safe Return" : "One-Way")
                if let radiusMiles, radiusMiles > 0 {
                    let dist = metric ? radiusMiles * 1.609344 : radiusMiles
                    Text("· \(dist, format: .number.precision(.fractionLength(1))) \(metric ? "km" : "mi")")
                        .foregroundStyle(P.textSecondary)
                }
            }
            .font(F.pill)
            .padding(.horizontal, S.md).padding(.vertical, S.sm)
            .background(P.surface1, in: M.capsule)
            .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
        }
    }
}

struct ScooterMapActionsOverlay: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics

    let showBatteryHint: Bool
    let isAutoFollowing: Bool
    let onRecenter: () -> Void
    let onSearch: () -> Void
    let onPlanner: () -> Void
    let onCopilot: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: S.sm) {
            Button(action: onRecenter) {
                HStack(spacing: S.xs) {
                    Image(systemName: "location.fill")
                    if !isAutoFollowing {
                        Text("Recenter").font(F.pill)
                    }
                }
                .padding(.horizontal, isAutoFollowing ? 0 : S.md)
                .font(F.reading).gloveTapTarget()
                .background(P.surface1, in: Capsule())
            }
            .accessibilityLabel("Center on my location")

            VStack(spacing: S.xs) {
                if showBatteryHint {
                    Text("Turn on and connect the scooter for battery range.")
                        .font(F.pill).foregroundStyle(P.textSecondary)
                }
                Button(action: onSearch) {
                    HStack {
                        Label("Where to?", systemImage: "magnifyingglass")
                        Spacer()
                        Image(systemName: "arrow.up.right")
                    }
                    .padding(.horizontal, S.lg).gloveTapTarget()
                    .background(P.surface2, in: Capsule())
                }
                HStack {
                    Button(action: onPlanner) {
                        Label("Trips", systemImage: "list.number").gloveTapTarget()
                    }
                    Spacer()
                    Button(action: onCopilot) {
                        Label("Copilot", systemImage: "waveform").gloveTapTarget()
                    }
                }
                .padding(.horizontal, S.md)
            }
            .padding(S.sm)
            .background(P.surface1, in: RoundedRectangle(cornerRadius: M.cardRadius))
        }
    }
}
