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
    @State private var locking = false
    @State private var lockedDone = false
    @State private var pinnedDone = false
    @State private var photoDone = false
    @State private var photoFailed = false
    @State private var reminderDone = false
    @State private var successTick = 0

    private var socPercent: Double? { appState.ride.data.telemetry.stateOfChargePercent.value }
    private var needsChargeTonight: Bool { (socPercent ?? 100) <= 55 }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: S.md) {
                    Text("Wrap up your ride at \(appState.ride.stop?.rack.title ?? "this rack").")
                        .font(F.detail)
                        .foregroundStyle(P.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(spacing: S.sm) {
                        actionRow(
                            title: lockedDone ? "Scooter Locked" : (locking ? "Locking Scooter…" : "Lock Scooter (BLE)"),
                            subtitle: appState.isBLEConnected ? "Secures motor & arms Motion Watch" : "Connect BLE to lock",
                            icon: lockedDone ? "checkmark.circle.fill" : "lock.fill",
                            tint: lockedDone ? P.regen : P.powerDrawAccent,
                            loading: locking,
                            completed: lockedDone,
                            disabled: !appState.isBLEConnected || appState.ride.data.moving || locking
                        ) {
                            locking = true
                            Task {
                                _ = await appState.exclusive(busy: .skippedDuplicate) { await appState.setScooterLocked(true) }
                                locking = false
                                lockedDone = true
                                successTick += 1
                            }
                        }

                        actionRow(
                            title: pinnedDone ? "Parking Pin Saved" : "Save Parking Pin",
                            subtitle: "Stores exact rack coordinates & timestamp",
                            icon: pinnedDone ? "checkmark.circle.fill" : "mappin.and.ellipse",
                            tint: pinnedDone ? P.regen : P.powerDrawAccent,
                            loading: false,
                            completed: pinnedDone,
                            disabled: false
                        ) {
                            appState.saveCurrentParkingSpot()
                            pinnedDone = true
                            successTick += 1
                        }

                        PhotosPicker(selection: $selectedPhoto, matching: .images) {
                            HStack(spacing: S.md) {
                                Image(systemName: photoDone ? "checkmark.circle.fill" : "camera.fill")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(photoDone ? P.regen : P.powerDrawAccent)
                                    .frame(width: 36, height: 36)
                                    .background(
                                        (photoDone ? P.regen : P.powerDrawAccent).opacity(0.14),
                                        in: RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous)
                                    )
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(photoDone ? "Rack Photo Saved" : "Attach Rack Photo")
                                        .font(F.detail.bold())
                                        .foregroundStyle(P.textPrimary)
                                    Text("Save a visual reference of where you locked up")
                                        .font(F.pill)
                                        .foregroundStyle(P.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: S.xs)
                                Image(systemName: photoDone ? "checkmark" : "chevron.right")
                                    .font(F.pill)
                                    .foregroundStyle(photoDone ? P.regen : P.textTertiary)
                            }
                            .padding(S.md)
                            .frame(maxWidth: .infinity, minHeight: M.minimumTouchTarget, alignment: .leading)
                            .background(P.surface1, in: RoundedRectangle(cornerRadius: M.cardRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: M.cardRadius, style: .continuous)
                                    .strokeBorder(photoDone ? P.regen.opacity(0.45) : P.hairline, lineWidth: M.hairlineWidth)
                            )
                        }
                        .onChange(of: selectedPhoto) { _, item in
                            guard let item else { return }
                            photoFailed = false
                            Task {
                                if let data = try? await item.loadTransferable(type: Data.self),
                                   let id = appState.parkingIDForPhoto(),
                                   let container = appState.modelContainer {
                                    do {
                                        try appState.ride.proximity.attachRackPhoto(
                                            data,
                                            to: id,
                                            repository: ParkingRepository(container: container),
                                            ride: appState.ride
                                        )
                                        photoDone = true
                                        successTick += 1
                                    } catch {
                                        photoFailed = true
                                    }
                                } else {
                                    photoFailed = true
                                }
                            }
                        }

                        if photoFailed {
                            Text("Couldn’t save rack photo. Save a parking pin first, then try again.")
                                .font(F.pill)
                                .foregroundStyle(P.caution)
                        }

                        if needsChargeTonight {
                            actionRow(
                                title: reminderDone ? "Charge Reminder Scheduled" : "Remind Me to Charge Tonight",
                                subtitle: "Battery is at \(Int((socPercent ?? 0).rounded()))% — schedules a 9:00 PM alert",
                                icon: reminderDone ? "checkmark.circle.fill" : "bolt.badge.clock.fill",
                                tint: reminderDone ? P.regen : P.caution,
                                loading: false,
                                completed: reminderDone,
                                disabled: reminderDone
                            ) {
                                appState.scheduleChargeTonightReminder()
                                reminderDone = true
                                successTick += 1
                            }
                        }
                    }
                }
                .padding(S.lg)
            }
            .scrollIndicators(.hidden)
            .background(P.canvas.ignoresSafeArea())
            .foregroundStyle(P.textPrimary)
            .font(F.detail)
            .monospacedDigit()
            .buttonStyle(.cockpitPress)
            .navigationTitle("Park & Lock")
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
        .presentationDetents([.medium, .large])
        .cockpitHaptic(DesignSystem.Haptics.success, trigger: successTick)
        .onChange(of: appState.ride.data.moving, initial: true) { _, moving in
            if moving { dismiss() }
        }
    }

    private func iconBadge(_ systemName: String, tint: Color) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 36, height: 36)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous))
    }

    private func actionRow(
        title: String,
        subtitle: String,
        icon: String,
        tint: Color,
        loading: Bool,
        completed: Bool,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: S.md) {
                ZStack {
                    if loading {
                        ObsidianInlineProgressRing(size: 18, tint: tint)
                            .frame(width: 36, height: 36)
                            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous))
                    } else {
                        iconBadge(icon, tint: tint)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(F.detail.bold())
                        .foregroundStyle(P.textPrimary)
                    Text(subtitle)
                        .font(F.pill)
                        .foregroundStyle(P.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: S.xs)
                if completed {
                    Text("Done")
                        .font(F.pill)
                        .foregroundStyle(P.regen)
                }
            }
            .padding(S.md)
            .frame(maxWidth: .infinity, minHeight: M.minimumTouchTarget, alignment: .leading)
            .cardSurface(M.cardRadius)
            .overlay(
                RoundedRectangle(cornerRadius: M.cardRadius, style: .continuous)
                    .strokeBorder(completed ? P.regen.opacity(0.45) : .clear, lineWidth: M.hairlineWidth)
            )
        }
        .disabled(disabled)
        .opacity(disabled && !completed ? 0.55 : 1)
    }
}
