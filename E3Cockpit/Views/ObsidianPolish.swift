import SwiftUI

extension View {
    func obsidianShimmer(active: Bool = true) -> some View {
        modifier(ObsidianShimmerModifier(active: active))
    }
}

private struct ObsidianShimmerModifier: ViewModifier {
    private typealias P = DesignSystem.Palette
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        content.overlay {
            if active && !reduceMotion {
                GeometryReader { proxy in
                    let width = max(proxy.size.width, 1)
                    LinearGradient(
                        colors: [.clear, P.surface2.opacity(0.65), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: width * 0.7)
                    .offset(x: phase * width * 1.4)
                }
                .clipped()
                .allowsHitTesting(false)
                .onAppear {
                    withAnimation(.linear(duration: 1.25).repeatForever(autoreverses: false)) {
                        phase = 1
                    }
                }
            }
        }
    }
}

struct PulsingStatusDot: View {
    let color: Color
    let pulsing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: DesignSystem.Spacing.sm, height: DesignSystem.Spacing.sm)
            .opacity(pulsing && !reduceMotion && dim ? 0.35 : 1)
            .onAppear { updatePulse(pulsing) }
            .onChange(of: pulsing) { _, active in updatePulse(active) }
    }

    private func updatePulse(_ active: Bool) {
        if active && !reduceMotion {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                dim = true
            }
        } else {
            withAnimation(DesignSystem.Motion.snappy) { dim = false }
        }
    }
}

struct ObsidianInlineProgressRing: View {
    private typealias P = DesignSystem.Palette
    var size: CGFloat = 14
    var tint: Color = P.powerDrawAccent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spin = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.72)
            .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(spin ? 360 : 0))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 0.85).repeatForever(autoreverses: false)) {
                    spin = true
                }
            }
            .accessibilityHidden(true)
    }
}

struct ObsidianSkeletonRow: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    var body: some View {
        VStack(alignment: .leading, spacing: S.xs) {
            RoundedRectangle(cornerRadius: S.xs, style: .continuous)
                .fill(P.surface2.opacity(0.65))
                .frame(maxWidth: 200, minHeight: 14, maxHeight: 14)
            RoundedRectangle(cornerRadius: S.xs, style: .continuous)
                .fill(P.surface2.opacity(0.4))
                .frame(maxWidth: 130, minHeight: 10, maxHeight: 10)
        }
        .padding(.horizontal, S.md)
        .padding(.vertical, S.sm)
        .frame(maxWidth: .infinity, minHeight: M.minimumTouchTarget, alignment: .leading)
        .background(P.surface1, in: RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous))
        .obsidianShimmer()
        .accessibilityHidden(true)
    }
}

struct ObsidianSkeletonList: View {
    var count: Int = 3
    var body: some View {
        VStack(spacing: DesignSystem.Spacing.sm) {
            ForEach(0..<count, id: \.self) { _ in
                ObsidianSkeletonRow()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading")
    }
}

struct CopilotThinkingPill: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step = 0

    var body: some View {
        HStack(spacing: S.xs) {
            ForEach(0..<3, id: \.self) { idx in
                Circle()
                    .fill(P.textSecondary)
                    .frame(width: 6, height: 6)
                    .opacity(reduceMotion ? 0.8 : (step == idx ? 1 : 0.3))
                    .scaleEffect(reduceMotion ? 1 : (step == idx ? 1.15 : 0.85))
            }
            Text("Thinking")
                .font(DesignSystem.Typography.pill)
                .foregroundStyle(P.textSecondary)
                .padding(.leading, S.xs)
        }
        .padding(.horizontal, S.md)
        .padding(.vertical, S.sm)
        .background(P.surface1, in: M.capsule)
        .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
        .task(id: reduceMotion) {
            guard !reduceMotion else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(320))
                guard !Task.isCancelled else { return }
                withAnimation(DesignSystem.Motion.snappy) { step = (step + 1) % 3 }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Copilot is thinking")
    }
}

struct FloatingCommandToast: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics

    let message: String
    let isError: Bool
    let dismiss: () -> Void

    private var icon: String {
        if isError { return "exclamationmark.triangle.fill" }
        let lower = message.lowercased()
        if lower.contains("unlock") { return "lock.open.fill" }
        if lower.contains("lock") { return "lock.fill" }
        if lower.contains("power off") || lower.contains("turn off") { return "power" }
        // Whole words only: "button", "connected" and "done" all contain "on".
        if lower.contains("wake") || lower.split(whereSeparator: { !$0.isLetter }).contains("on") { return "bolt.fill" }
        if lower.contains("light") { return "sparkles" }
        if lower.contains("preset") { return "checkmark.seal.fill" }
        return "checkmark.circle.fill"
    }

    private var accent: Color {
        isError ? P.caution : P.regen
    }

    var body: some View {
        Button(action: dismiss) {
            HStack(spacing: S.sm) {
                Image(systemName: icon)
                    .font(F.detail)
                    .foregroundStyle(accent)
                Text(message)
                    .font(F.detail)
                    .foregroundStyle(P.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, S.lg)
            .padding(.vertical, S.sm + 2)
            .background(P.surface1.opacity(0.92), in: M.capsule)
            .background(.ultraThinMaterial, in: M.capsule)
            .overlay(M.capsule.strokeBorder(isError ? P.caution.opacity(0.45) : P.hairline, lineWidth: M.hairlineWidth))
        }
        .buttonStyle(.cockpitPress)
        .padding(.horizontal, S.lg)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Tap to dismiss")
    }
}

struct ObsidianEmptyState: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography

    let icon: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: S.sm) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(P.textTertiary)
            Text(title)
                .font(F.detail.bold())
                .foregroundStyle(P.textPrimary)
                .multilineTextAlignment(.center)
            Text(subtitle)
                .font(F.pill)
                .foregroundStyle(P.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, S.xl)
        .padding(.horizontal, S.lg)
        .accessibilityElement(children: .combine)
    }
}
