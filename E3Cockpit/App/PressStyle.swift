import SwiftUI

/// The one tap style: a small dip and dim, so every control answers the finger.
struct CockpitPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PressBody(configuration: configuration)
    }

    private struct PressBody: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.4)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.965 : 1)
                .animation(reduceMotion ? nil : DesignSystem.Motion.press, value: configuration.isPressed)
        }
    }
}

extension ButtonStyle where Self == CockpitPressStyle {
    static var cockpitPress: CockpitPressStyle { .init() }
}

extension View {
    /// Matte surface with the hairline edge every card and tile shares.
    func cardSurface(_ radius: CGFloat = DesignSystem.Metrics.cardRadius,
                     fill: Color = DesignSystem.Palette.surface1) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(fill, in: shape)
            .overlay {
                shape.strokeBorder(DesignSystem.Palette.hairline, lineWidth: DesignSystem.Metrics.hairlineWidth)
                    .allowsHitTesting(false)
            }
    }
}
