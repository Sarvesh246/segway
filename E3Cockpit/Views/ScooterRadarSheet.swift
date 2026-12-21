import SwiftUI

struct ScooterRadarSheet: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss

    private var radar: ScooterRadarService { appState.ride.radar }
    private var ringColor: Color {
        switch radar.band {
        case .searching, .cold: P.textSecondary
        case .warm: P.caution
        case .hot, .rightHere: P.regen
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: S.xl) {
                Spacer()
                ZStack {
                    ForEach([1.0, 0.72, 0.46], id: \.self) { scale in
                        Circle()
                            .stroke(ringColor.opacity(0.18 + radar.normalizedStrength * 0.25), lineWidth: 1.5)
                            .frame(width: 220 * scale, height: 220 * scale)
                    }
                    Circle()
                        .fill(ringColor.opacity(0.16 + radar.normalizedStrength * 0.22))
                        .frame(width: 96 + radar.normalizedStrength * 96, height: 96 + radar.normalizedStrength * 96)
                        .animation(.easeOut(duration: 0.25), value: radar.normalizedStrength)

                    VStack(spacing: S.xs) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 32, weight: .semibold))
                            .foregroundStyle(ringColor)
                        Text(radar.band.rawValue)
                            .font(F.reading)
                            .foregroundStyle(P.textPrimary)
                        if let rssi = radar.smoothedRSSI {
                            Text("\(Int(rssi.rounded())) dBm")
                                .font(F.pill)
                                .monospacedDigit()
                                .foregroundStyle(P.textSecondary)
                        } else {
                            Text("Walk slowly to pick up BLE signal")
                                .font(F.pill)
                                .foregroundStyle(P.textSecondary)
                        }
                    }
                }
                .frame(height: 240)

                Text("Haptic Geiger ticks speed up as you move closer to your E3 Pro.")
                    .font(F.pill)
                    .foregroundStyle(P.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, S.lg)

                Button {
                    Task { await appState.flashFinderLights() }
                } label: {
                    let cd = radar.flashCooldownRemaining
                    Label(
                        cd > 0 ? "Flash Lights (\(cd)s)" : "Flash Rear Lights",
                        systemImage: "light.beacon.max"
                    )
                    .font(F.detail)
                    .frame(maxWidth: .infinity, minHeight: M.minimumTouchTarget)
                }
                .buttonStyle(.borderedProminent)
                .tint(P.powerDrawAccent)
                .disabled(!appState.isBLEConnected || !appState.ride.data.stopped || radar.flashCooldownRemaining > 0)
                .padding(.horizontal, S.lg)

                Spacer()
            }
            .background(P.canvas.ignoresSafeArea())
            .navigationTitle("Find My Scooter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onAppear {
            radar.start { [weak appState] in
                appState?.ride.proximity.filteredRSSI.live
            }
        }
        .onDisappear {
            radar.stop()
        }
    }
}
