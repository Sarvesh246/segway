import SwiftUI

/// High-visibility countdown overlay when RideMotionMonitor detects a hard impact + 15s stillness.
struct ImpactCheckInBanner: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    let phase: RideMotionMonitor.ImpactPhase
    let onCancel: () -> Void

    var body: some View {
        switch phase {
        case .checkInCountdown(let seconds):
            VStack(spacing: S.sm) {
                HStack(spacing: S.sm) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(P.critical)
                    Text("Hard Impact Detected — Sending SOS in \(seconds)s")
                        .font(F.detail)
                        .monospacedDigit()
                        .foregroundStyle(P.textPrimary)
                    Spacer()
                }
                Button(action: onCancel) {
                    Text("I’m OK — Cancel Alert")
                        .font(F.detail.bold())
                        .frame(maxWidth: .infinity)
                        .gloveTapTarget()
                        .foregroundStyle(P.canvas)
                        .background(P.regen, in: M.capsule)
                }
                .buttonStyle(.cockpitPress)
            }
            .padding(S.md)
            .background(P.surface1.opacity(0.96), in: RoundedRectangle(cornerRadius: M.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: M.cardRadius, style: .continuous)
                    .strokeBorder(P.critical, lineWidth: 2)
            )
            .padding(.horizontal, S.md)

        case .alertSent:
            HStack(spacing: S.sm) {
                Image(systemName: "sos.circle.fill")
                    .font(F.reading)
                    .foregroundStyle(P.critical)
                Text("Emergency alert dispatched with GPS coordinates.")
                    .font(F.pill)
                    .foregroundStyle(P.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: S.xs)
                Button("Dismiss", action: onCancel)
                    .font(F.pill.bold())
                    .foregroundStyle(P.powerDrawAccent)
                    .padding(.horizontal, S.sm)
                    .frame(minHeight: 36)
            }
            .padding(S.md)
            .cardSurface(M.cardRadius)
            .overlay(
                RoundedRectangle(cornerRadius: M.cardRadius, style: .continuous)
                    .strokeBorder(P.critical.opacity(0.6), lineWidth: M.hairlineWidth)
            )
            .padding(.horizontal, S.md)

        case .idle, .observingStillness:
            EmptyView()
        }
    }
}
