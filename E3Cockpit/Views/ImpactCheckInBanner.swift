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
                        .font(F.detail)
                        .frame(maxWidth: .infinity, minHeight: M.minimumTouchTarget)
                }
                .buttonStyle(.borderedProminent)
                .tint(P.regen)
            }
            .padding(S.md)
            .background(P.surface1, in: RoundedRectangle(cornerRadius: M.cardRadius))
            .overlay(
                RoundedRectangle(cornerRadius: M.cardRadius)
                    .stroke(P.critical, lineWidth: 2)
            )
            .padding(.horizontal, S.md)

        case .alertSent:
            HStack(spacing: S.sm) {
                Image(systemName: "sos.circle.fill")
                    .foregroundStyle(P.critical)
                Text("Emergency alert dispatched with GPS coordinates.")
                    .font(F.pill)
                    .foregroundStyle(P.textPrimary)
                Spacer()
                Button("Dismiss", action: onCancel)
                    .font(F.pill)
            }
            .padding(S.md)
            .background(P.surface1, in: RoundedRectangle(cornerRadius: M.cardRadius))
            .padding(.horizontal, S.md)

        case .idle, .observingStillness:
            EmptyView()
        }
    }
}
