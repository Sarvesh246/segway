import SwiftUI

struct SettingsSafetyCard: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing

    @Bindable var appState: AppState
    @State private var showGeofences = false

    private var antiTheft: AntiTheftWatchService { appState.ride.antiTheft }
    private var motion: RideMotionMonitor { appState.ride.motionMonitor }

    var body: some View {
        SettingsSection("Safety, Security & Campus") {
            SettingsToggle(
                icon: "shield.lefthalf.filled",
                title: "Anti-theft Motion Watch",
                subtitle: "Alert if locked scooter moves",
                isOn: Binding(
                    get: { antiTheft.isMotionWatchEnabled },
                    set: { antiTheft.isMotionWatchEnabled = $0 }
                )
            )
            SettingsToggle(
                icon: "antenna.radiowaves.left.and.right.slash",
                title: "BLE Tether Alarm",
                subtitle: "Alert if locked scooter disconnects unexpectedly",
                isOn: Binding(
                    get: { antiTheft.isTetherAlarmEnabled },
                    set: { antiTheft.isTetherAlarmEnabled = $0 }
                )
            )
            SettingsToggle(
                icon: "hand.tap",
                title: "Pocket Haptic Navigation",
                subtitle: "Distinct right, left, and arrival vibration patterns",
                isOn: Binding(
                    get: { appState.ride.speechCoordinator.haptics.isEnabled },
                    set: { appState.ride.speechCoordinator.haptics.isEnabled = $0 }
                )
            )
            SettingsToggle(
                icon: "sos",
                title: "Fall & Impact Check-In",
                subtitle: "30s countdown after hard impact + 15s stillness",
                isOn: Binding(
                    get: { motion.isImpactCheckInEnabled },
                    set: { motion.isImpactCheckInEnabled = $0 }
                )
            )

            VStack(alignment: .leading, spacing: S.xs) {
                Text("Emergency Contact Webhook (HTTPS)")
                    .font(SettingsStyle.detail)
                    .foregroundStyle(P.textSecondary)
                TextField(
                    "https://hooks.example.com/sos",
                    text: Binding(
                        get: { motion.emergencyWebhookURL },
                        set: { motion.emergencyWebhookURL = $0 }
                    )
                )
                .font(SettingsStyle.title)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(.horizontal, S.md)
                .frame(minHeight: SettingsStyle.controlHeight)
                .background(P.canvas, in: RoundedRectangle(cornerRadius: DesignSystem.Metrics.controlRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DesignSystem.Metrics.controlRadius, style: .continuous)
                        .strokeBorder(P.hairline, lineWidth: DesignSystem.Metrics.hairlineWidth)
                )
            }
            .padding(.vertical, S.xs)

            SettingsAction(
                icon: "mappin.and.ellipse",
                title: "Campus Zones",
                subtitle: "Dismount & construction avoidance",
                value: "\(appState.ride.geofences.zones.count)"
            ) {
                showGeofences = true
            }
        }
        .sheet(isPresented: $showGeofences) {
            GeofenceManagerSheet(
                anchorCoordinate: appState.ride.riderPosition ?? appState.ride.camera.value?.target,
                moving: appState.ride.data.moving
            )
        }
    }
}
