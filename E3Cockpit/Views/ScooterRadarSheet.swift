import SwiftUI

struct ScooterRadarSheet: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var flashTick = 0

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
            VStack(spacing: S.lg) {
                statusHeader
                    .padding(.top, S.sm)

                Spacer(minLength: S.sm)

                radarScope

                VStack(spacing: S.sm) {
                    signalStrengthBar
                    Text("Haptic Geiger ticks speed up as you walk closer to your E3 Pro.")
                        .font(F.pill)
                        .foregroundStyle(P.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, S.lg)

                Spacer(minLength: S.sm)

                flashActionSection
                    .padding(.horizontal, S.lg)
                    .padding(.bottom, S.md)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(P.canvas.ignoresSafeArea())
            .foregroundStyle(P.textPrimary)
            .font(F.detail)
            .monospacedDigit()
            .buttonStyle(.cockpitPress)
            .navigationTitle("Find My Scooter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(P.powerDrawAccent)
        .obsidianSheetChrome()
        .cockpitHaptic(DesignSystem.Haptics.impact, trigger: flashTick)
        .onAppear {
            radar.start { [weak appState] in
                appState?.ride.proximity.filteredRSSI.live
            }
        }
        .onDisappear {
            radar.stop()
        }
        .onChange(of: appState.ride.data.moving, initial: true) { _, moving in
            if moving { dismiss() }
        }
    }

    private var statusHeader: some View {
        HStack(spacing: S.sm) {
            PulsingStatusDot(
                color: appState.isBLEConnected ? P.regen : P.caution,
                pulsing: radar.smoothedRSSI == nil
            )
            Text(appState.isBLEConnected ? "BLE Radar Active" : "Searching for Scooter BLE")
                .font(F.pill)
                .foregroundStyle(P.textSecondary)
        }
        .padding(.horizontal, S.md)
        .padding(.vertical, S.xs + 2)
        .background(P.surface1, in: M.capsule)
        .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
    }

    private var radarScope: some View {
        ZStack {
            ForEach([1.0, 0.72, 0.46], id: \.self) { scale in
                Circle()
                    .stroke(ringColor.opacity(0.18 + radar.normalizedStrength * 0.28), lineWidth: 1.5)
                    .frame(width: 236 * scale, height: 236 * scale)
            }
            Circle()
                .fill(ringColor.opacity(0.14 + radar.normalizedStrength * 0.22))
                .frame(width: 100 + radar.normalizedStrength * 100, height: 100 + radar.normalizedStrength * 100)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: radar.normalizedStrength)

            VStack(spacing: S.xs) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(ringColor)
                Text(radar.band.rawValue)
                    .font(F.reading.bold())
                    .foregroundStyle(P.textPrimary)
                if let rssi = radar.smoothedRSSI {
                    Text("\(Int(rssi.rounded())) dBm")
                        .font(F.pill)
                        .foregroundStyle(P.textSecondary)
                        .contentTransition(.numericText())
                } else {
                    Text("Walk slowly to pick up signal")
                        .font(F.pill)
                        .foregroundStyle(P.textSecondary)
                }
            }
            .padding(.horizontal, S.lg)
        }
        .frame(height: 248)
        .accessibilityElement(children: .combine)
    }

    private var signalStrengthBar: some View {
        VStack(spacing: S.xs) {
            HStack {
                Text("Signal strength")
                    .font(F.pill)
                    .foregroundStyle(P.textSecondary)
                Spacer()
                Text(radar.smoothedRSSI == nil ? "—" : "\(Int((radar.normalizedStrength * 100).rounded()))%")
                    .font(F.pill.bold())
                    .foregroundStyle(ringColor)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    M.capsule.fill(P.surface2)
                    M.capsule.fill(ringColor)
                        .frame(width: max(6, proxy.size.width * radar.normalizedStrength))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: radar.normalizedStrength)
                }
            }
            .frame(height: 6)
        }
        .padding(S.md)
        .cardSurface(M.controlRadius)
    }

    private var flashActionSection: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let cd = radar.flashCooldownRemaining
            let canFlash = appState.isBLEConnected && appState.ride.data.stopped && cd == 0
            VStack(spacing: S.xs) {
                Button {
                    flashTick += 1
                    Task { await appState.flashFinderLights() }
                } label: {
                    Label(
                        cd > 0 ? "Flash Lights (\(cd)s)" : "Flash Rear Lights",
                        systemImage: "light.beacon.max"
                    )
                    .font(F.detail.bold())
                    .frame(maxWidth: .infinity)
                    .gloveTapTarget()
                    .foregroundStyle(canFlash ? P.canvas : P.textSecondary)
                    .background(canFlash ? P.powerDraw : P.surface2, in: M.capsule)
                    .overlay(M.capsule.strokeBorder(canFlash ? .clear : P.hairline, lineWidth: M.hairlineWidth))
                }
                .disabled(!canFlash)

                if !appState.isBLEConnected {
                    Text("Connect to your scooter to flash the rear lights.")
                        .font(F.pill)
                        .foregroundStyle(P.textSecondary)
                }
            }
        }
    }
}
