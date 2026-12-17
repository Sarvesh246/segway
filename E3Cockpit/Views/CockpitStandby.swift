import SwiftUI

struct CockpitStandby: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    let ride: CockpitRide
    let wide: Bool
    let exit: () -> Void

    var body: some View {
        let layout = wide ? AnyLayout(HStackLayout(spacing: S.lg)) : AnyLayout(VStackLayout(spacing: S.lg))
        layout {
            Image("e3pro_base")
                .resizable().scaledToFit().accessibilityHidden(true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: S.md) {
                Label(ride.data.connected ? "Waiting for readings" : "Connect your E3 Pro",
                      systemImage: "antenna.radiowaves.left.and.right")
                    .font(F.reading)
                Text(ride.data.connected
                     ? "Bluetooth is connected. Speed and battery readings are unavailable."
                     : "Turn on your scooter and close the Segway app before connecting.")
                    .foregroundStyle(P.textSecondary)
                    .multilineTextAlignment(.center)
                Button {
                    guard !ride.data.moving else { return }
                    exit()
                    ride.send?(ride.data.connected ? .open(.developer) : .connectBLE)
                } label: {
                    Text(ride.data.connected ? "Connection details" : "Connect")
                        .frame(maxWidth: .infinity).gloveTapTarget()
                        .foregroundStyle(P.canvas)
                        .background(P.powerDraw, in: DesignSystem.Metrics.capsule)
                }
                .disabled(ride.send == nil || ride.data.moving)
            }
            .frame(maxWidth: .infinity)
            .cockpitCard()
        }
        .padding(.bottom, S.sm)
    }
}
