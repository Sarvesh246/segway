import SwiftUI

/// First run: pairing is the one thing worth doing, so it gets the big button.
struct ParkedPairingCard: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography

    let pair: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: S.md) {
            VStack(alignment: .leading, spacing: S.xs) {
                Text("Pair your scooter").font(F.reading.bold())
                Text("Use your pairing link or QR code to see battery, range and controls.")
                    .font(F.detail).foregroundStyle(P.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: pair) {
                Label("Pair scooter", systemImage: "qrcode.viewfinder")
                    .frame(maxWidth: .infinity).gloveTapTarget()
                    .foregroundStyle(P.canvas)
                    .background(P.powerDraw, in: DesignSystem.Metrics.capsule)
            }
        }
        .cockpitCard()
    }
}
