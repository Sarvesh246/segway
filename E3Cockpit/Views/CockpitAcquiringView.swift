import SwiftUI

/// Covers the map until there is a fix, so a blank tile grid never looks like a broken screen.
struct CockpitAcquiringView: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography

    let denied: Bool
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            P.canvas
            ForEach(1..<4, id: \.self) { ring in
                Circle()
                    .strokeBorder(P.hairline.opacity(1 - Double(ring) * 0.22), lineWidth: 1)
                    .frame(width: CGFloat(ring) * 110, height: CGFloat(ring) * 110)
            }
            VStack(spacing: S.sm) {
                Image(systemName: denied ? "location.slash.fill" : "location.fill")
                    .font(F.instrument)
                    .foregroundStyle(denied ? P.caution : P.powerDrawAccent)
                    .symbolEffect(.pulse, isActive: !denied && !reduceMotion)
                Text(denied ? "Location is off" : "Finding GPS")
                    .font(F.reading)
                if denied {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .font(F.detail).foregroundStyle(P.powerDrawAccent).gloveTapTarget()
                }
            }
            .padding(S.lg)
            .background(P.canvas, in: Circle())
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
    }
}
