import SwiftUI

/// Pull from a screen edge and the destination follows the finger until you let go.
struct EdgeSwipePeek: ViewModifier {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography

    struct Target {
        let title: String
        let icon: String
        let open: () -> Void
    }

    let width: CGFloat
    let enabled: Bool
    let leading: Target?
    let trailing: Target?
    @GestureState(resetTransaction: Transaction(animation: DesignSystem.Motion.arrive)) private var pull: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var threshold: CGFloat { width * 0.3 }
    private var armed: Bool { abs(pull) >= threshold }

    func body(content: Content) -> some View {
        content
            .offset(x: reduceMotion ? 0 : pull * 0.18)
            .overlay(alignment: pull > 0 ? .leading : .trailing) {
                if pull != 0, let target = pull > 0 ? leading : trailing {
                    peek(target).frame(width: abs(pull)).ignoresSafeArea()
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: S.md)
                    .updating($pull) { drag, state, _ in
                        state = offset(for: drag) ?? 0
                    }
                    .onEnded { drag in
                        guard let value = offset(for: drag) else { return }
                        let flung = abs(drag.predictedEndTranslation.width) > width * 0.55
                        guard abs(value) >= threshold || flung else { return }
                        (value > 0 ? leading : trailing)?.open()
                    }
            )
            .sensoryFeedback(DesignSystem.Haptics.impact, trigger: armed) { _, now in now }
    }

    /// Only drags that start at an edge and travel sideways count.
    private func offset(for drag: DragGesture.Value) -> CGFloat? {
        guard enabled, width > 0 else { return nil }
        let dx = drag.translation.width
        guard abs(dx) > abs(drag.translation.height) * 1.4 else { return nil }
        let edge = DesignSystem.Dashboard.edgeZone
        if leading != nil, drag.startLocation.x < edge, dx > 0 { return dx }
        if trailing != nil, drag.startLocation.x > width - edge, dx < 0 { return dx }
        return nil
    }

    private func peek(_ target: Target) -> some View {
        ZStack {
            armed ? P.surface2 : P.surface1
            VStack(spacing: S.sm) {
                Image(systemName: target.icon).font(F.instrument)
                    .foregroundStyle(armed ? P.powerDraw : P.powerDrawAccent)
                    .scaleEffect(armed ? 1.18 : 1)
                Text(armed ? "Release" : target.title).font(F.pill).lineLimit(1).fixedSize()
            }
            .opacity(min(1, abs(pull) / 60))
        }
        .animation(reduceMotion ? nil : DesignSystem.Motion.snappy, value: armed)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
