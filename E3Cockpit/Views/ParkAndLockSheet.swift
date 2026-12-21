import PhotosUI
import SwiftUI

struct ParkAndLockSheet: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var lockedDone = false
    @State private var pinnedDone = false
    @State private var reminderDone = false

    private var socPercent: Double? { appState.ride.data.telemetry.stateOfChargePercent.value }
    private var needsChargeTonight: Bool { (socPercent ?? 100) <= 55 }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: S.md) {
                Text("Wrap up your ride at \(appState.ride.stop?.rack.title ?? "this rack").")
                    .font(F.detail)
                    .foregroundStyle(P.textSecondary)

                VStack(spacing: S.sm) {
                    actionRow(
                        title: lockedDone ? "Scooter Locked" : "Lock Scooter (BLE)",
                        subtitle: appState.isBLEConnected ? "Secures motor & arms Motion Watch" : "Connect BLE to lock",
                        icon: lockedDone ? "checkmark.circle.fill" : "lock.fill",
                        tint: lockedDone ? P.regen : P.powerDrawAccent,
                        disabled: !appState.isBLEConnected || appState.ride.data.moving
                    ) {
                        Task {
                            _ = await appState.exclusive(busy: .skippedDuplicate) { await appState.setScooterLocked(true) }
                            lockedDone = true
                        }
                    }

                    actionRow(
                        title: pinnedDone ? "Parking Pin Saved" : "Save Parking Pin",
                        subtitle: "Stores exact rack coordinates & timestamp",
                        icon: pinnedDone ? "checkmark.circle.fill" : "mappin.and.ellipse",
                        tint: pinnedDone ? P.regen : P.powerDrawAccent,
                        disabled: false
                    ) {
                        appState.saveCurrentParkingSpot()
                        pinnedDone = true
                    }

                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        HStack(spacing: S.md) {
                            Image(systemName: "camera.fill")
                                .font(.title3)
                                .foregroundStyle(P.powerDrawAccent)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Attach Rack Photo")
                                    .font(F.detail)
                                    .foregroundStyle(P.textPrimary)
                                Text("Save a visual reference of where you locked up")
                                    .font(F.pill)
                                    .foregroundStyle(P.textSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .foregroundStyle(P.textSecondary)
                        }
                        .padding(S.md)
                        .background(P.surface1, in: RoundedRectangle(cornerRadius: M.cardRadius))
                    }
                    .onChange(of: selectedPhoto) { _, item in
                        guard let item else { return }
                        Task {
                            if let data = try? await item.loadTransferable(type: Data.self),
                               let id = appState.parkingIDForPhoto(),
                               let container = appState.modelContainer {
                                try? appState.ride.proximity.attachRackPhoto(
                                    data,
                                    to: id,
                                    repository: ParkingRepository(container: container),
                                    ride: appState.ride
                                )
                            }
                        }
                    }

                    if needsChargeTonight {
                        actionRow(
                            title: reminderDone ? "Charge Reminder Scheduled" : "Remind Me to Charge Tonight",
                            subtitle: "Battery is at \(Int((socPercent ?? 0).rounded()))% — schedules a 9:00 PM alert",
                            icon: reminderDone ? "checkmark.circle.fill" : "bolt.badge.clock.fill",
                            tint: reminderDone ? P.regen : P.caution,
                            disabled: reminderDone
                        ) {
                            appState.scheduleChargeTonightReminder()
                            reminderDone = true
                        }
                    }
                }

                Spacer()
            }
            .padding(S.lg)
            .background(P.canvas.ignoresSafeArea())
            .navigationTitle("Park & Lock")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func actionRow(
        title: String,
        subtitle: String,
        icon: String,
        tint: Color,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: S.md) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(tint)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(F.detail)
                        .foregroundStyle(P.textPrimary)
                    Text(subtitle)
                        .font(F.pill)
                        .foregroundStyle(P.textSecondary)
                }
                Spacer()
            }
            .padding(S.md)
            .background(P.surface1, in: RoundedRectangle(cornerRadius: M.cardRadius))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1)
    }
}
