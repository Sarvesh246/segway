import SwiftUI

struct ExploreBubblePill: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics

    @Binding var mode: ReachMode
    let radiusMiles: ProvenancedValue<Double>
    private var title: String {
        switch mode {
        case .roundTrip: "Round trip"
        case .oneWay: "One way"
        case .reserve: "Keep reserve"
        }
    }
    let metric: Bool

    var body: some View {
        Button {
            switch mode {
            case .roundTrip: mode = .oneWay
            case .oneWay: mode = .reserve
            case .reserve: mode = .roundTrip
            }
        } label: {
            HStack(spacing: S.xs) {
                Image(systemName: mode == .roundTrip ? "arrow.uturn.left.circle.fill" : "arrow.up.right.circle.fill")
                    .foregroundStyle(P.powerDrawAccent)
                Text(title)
                if let radiusMiles = radiusMiles.value, radiusMiles > 0 {
                    let dist = metric ? radiusMiles * 1.609344 : radiusMiles
                    Text("· ~\(dist, format: .number.precision(.fractionLength(1))) \(metric ? "km" : "mi")")
                        .foregroundStyle(P.textSecondary)
                }
            }
            .font(F.pill)
            .padding(.horizontal, S.md).padding(.vertical, S.sm)
            .background(P.surface1, in: M.capsule)
            .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
            .gloveTapTarget()
        }
        .accessibilityHint("Changes how the riding range is drawn")
        .cockpitHaptic(DesignSystem.Haptics.selection, trigger: mode)
    }
}

struct ScooterMapActionsOverlay: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics

    let compact: Bool
    let showBatteryHint: Bool
    let isAutoFollowing: Bool
    let onRecenter: () -> Void
    let onSearch: () -> Void
    let onPlanner: () -> Void
    let onCopilot: () -> Void

    var body: some View {
        if compact {
            HStack(spacing: S.sm) {
                compactAction("Where to?", "magnifyingglass", onSearch)
                compactAction("Trips", "list.number", onPlanner)
                compactAction("Copilot", "waveform", onCopilot)
                Spacer()
                compactAction("Center on my location", "location.fill", onRecenter)
            }
        } else { standard }
    }

    private func compactAction(_ title: String, _ icon: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: icon)
                .font(F.reading)
                .gloveTapTarget()
                .background(P.surface1.opacity(0.95), in: Circle())
                .overlay(Circle().strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
        }.accessibilityLabel(title)
    }

    private var standard: some View {
        VStack(alignment: .trailing, spacing: S.sm) {
            Button(action: onRecenter) {
                HStack(spacing: S.xs) {
                    Image(systemName: "location.fill")
                        .foregroundStyle(isAutoFollowing ? P.textPrimary : P.powerDrawAccent)
                    if !isAutoFollowing {
                        Text("Recenter").font(F.pill.bold())
                    }
                }
                .padding(.horizontal, isAutoFollowing ? 0 : S.md)
                .font(F.reading).gloveTapTarget()
                .background(P.surface1.opacity(0.95), in: Capsule())
                .overlay(Capsule().strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
            }
            .accessibilityLabel("Center on my location")

            VStack(spacing: S.xs) {
                if showBatteryHint {
                    Text("Turn on and connect the scooter for battery range.")
                        .font(F.pill).foregroundStyle(P.textSecondary)
                        .padding(.top, S.xs)
                }
                Button(action: onSearch) {
                    HStack {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(P.powerDrawAccent)
                        Text("Where to?")
                            .font(F.detail.bold())
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .foregroundStyle(P.powerDrawAccent)
                    }
                    .padding(.horizontal, S.lg).gloveTapTarget()
                    .background(P.surface2, in: Capsule())
                    .overlay(Capsule().strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
                }
                HStack(spacing: 0) {
                    Button(action: onPlanner) {
                        Label("Trips", systemImage: "list.number")
                            .frame(maxWidth: .infinity)
                            .gloveTapTarget()
                    }
                    Rectangle()
                        .fill(P.hairline.opacity(0.6))
                        .frame(width: M.hairlineWidth, height: 24)
                    Button(action: onCopilot) {
                        Label("Copilot", systemImage: "waveform")
                            .frame(maxWidth: .infinity)
                            .gloveTapTarget()
                    }
                }
            }
            .padding(S.sm)
            .cardSurface(M.cardRadius, fill: P.surface1.opacity(0.95))
        }
    }
}
