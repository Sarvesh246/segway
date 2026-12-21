import PhotosUI
import SwiftUI

struct ParkedStatus: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    var data = ParkedSnapshot()
    var send: ((ParkedAction) -> Void)?
    var proximity: ProximityManager?
    var onAttachRackPhoto: ((Data) -> Void)?
    let connecting: Bool
    let connectionMessage: String?
    var showsConnect = true
    @State private var photoLoadFailed = false
    @State private var hasPairing = false
    @State private var showCamera = false
    @State private var selectedPhoto: PhotosPickerItem?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var t: ScooterTelemetry { data.telemetry }
    /// Offered beside a parked scooter too, including one still connected and locked.
    private var canPhotograph: Bool {
        guard onAttachRackPhoto != nil, !data.moving else { return false }
        return data.parking != nil || (data.stopped && t.isLocked.live == true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: S.sm) {
            HStack(spacing: S.sm) {
                VStack(alignment: .leading, spacing: S.xs) {
                    Text("Segway E3 Pro").font(F.reading.bold()).lineLimit(1).minimumScaleFactor(0.72)
                    HStack(spacing: S.sm) {
                        PulsingStatusDot(
                            color: data.connected ? P.regen : (connecting ? P.powerDrawAccent : P.stale),
                            pulsing: connecting && !data.connected
                        )
                        Text(status)
                            .font(F.pill)
                            .foregroundStyle(P.textSecondary)
                            .contentTransition(.opacity)
                        if data.connected, let mode = t.modeLabel.live {
                            Text(mode)
                                .font(F.pill)
                                .foregroundStyle(P.textPrimary)
                                .padding(.horizontal, S.sm)
                                .padding(.vertical, 2)
                                .background(P.surface2, in: M.capsule)
                                .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
                                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        }
                    }
                    .animation(reduceMotion ? nil : DesignSystem.Motion.snappy, value: connecting)
                    .animation(reduceMotion ? nil : DesignSystem.Motion.snappy, value: data.connected)
                }
                Spacer(minLength: S.xs)
                if !data.connected && showsConnect {
                    Button { send?(.connectBLE) } label: {
                        Text(connecting ? "Connecting…" : (hasPairing ? "Connect" : "Pair"))
                            .font(F.detail)
                            .foregroundStyle(connecting ? P.textSecondary : P.powerDrawAccent)
                            .padding(.horizontal, S.sm)
                            .gloveTapTarget()
                            .contentTransition(.opacity)
                    }.disabled(connecting)
                    .animation(reduceMotion ? nil : DesignSystem.Motion.snappy, value: connecting)
                }
                Button { send?(.open(.settings)) } label: {
                    Image(systemName: "gearshape").font(F.reading).gloveTapTarget()
                        .background(P.surface1, in: Circle())
                        .overlay(Circle().strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
                }.accessibilityLabel("Settings")
            }
            if let connectionMessage { Text(connectionMessage).font(F.pill).foregroundStyle(P.caution) }
            if canPhotograph {
                HStack(spacing: S.sm) {
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button { showCamera = true } label: {
                            Label("Take rack photo", systemImage: "camera")
                                .font(F.pill.bold())
                                .foregroundStyle(P.powerDrawAccent)
                                .padding(.horizontal, S.md)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(P.surface1, in: M.capsule)
                                .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
                        }
                        .fullScreenCover(isPresented: $showCamera) {
                            CameraCapture { image in onAttachRackPhoto?(image) }.ignoresSafeArea()
                        }
                    }
                    PhotosPicker(selection: $selectedPhoto, matching: .images) {
                        Label(data.photo == nil ? "Rack photo" : "Replace photo", systemImage: "photo")
                            .font(F.pill.bold())
                            .foregroundStyle(P.powerDrawAccent)
                            .padding(.horizontal, S.md)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(P.surface1, in: M.capsule)
                            .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
                    }
                    .task(id: selectedPhoto) {
                        guard let item = selectedPhoto else { return }
                        let image = try? await item.loadTransferable(type: Data.self)
                        guard !Task.isCancelled else { return }
                        photoLoadFailed = image == nil
                        if let image { onAttachRackPhoto?(image) }
                        selectedPhoto = nil
                    }
                }
                if photoLoadFailed || proximity?.lastPhotoError != nil {
                    Text("Couldn’t save this photo. Try another image.").drawerNote()
                }
            }
        }.disabled(data.moving || send == nil)
        .task(id: "\(data.connected)-\(connecting)") {
            hasPairing = (try? KeychainCredentialStore.shared.loadBLEPairing()) != nil
        }
    }

    private var status: String {
        if !data.connected { return connecting ? "Connecting…" : (hasPairing ? "Offline" : "Ready to pair") }
        switch t.isScooterAwake.live {
        case true: return "Connected · On"
        case false: return "Connected · Standby"
        case nil: return "Connected · Checking power…"
        }
    }
}
