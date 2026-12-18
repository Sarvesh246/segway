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
    @State private var photoLoadFailed = false
    @State private var selectedPhoto: PhotosPickerItem?
    private var t: ScooterTelemetry { data.telemetry }
    private var hasPairing: Bool { (try? KeychainCredentialStore.shared.loadBLEPairing()) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: S.sm) {
            HStack(spacing: S.sm) {
                VStack(alignment: .leading, spacing: S.xs) {
                    Text("Segway E3 Pro").font(F.reading.bold()).lineLimit(1).minimumScaleFactor(0.72)
                    HStack(spacing: S.sm) {
                        Circle().fill(data.connected ? P.regen : P.stale)
                            .frame(width: S.sm, height: S.sm)
                        Text(status).font(F.pill).foregroundStyle(P.textSecondary)
                    }
                }
                Spacer(minLength: S.xs)
                if !data.connected {
                    Button { send?(.connectBLE) } label: {
                        if connecting { ProgressView().gloveTapTarget() }
                        else {
                            Text(hasPairing ? "Connect" : "Pair")
                                .foregroundStyle(P.powerDrawAccent).gloveTapTarget()
                        }
                    }.disabled(connecting)
                }
                Button { send?(.open(.settings)) } label: {
                    Image(systemName: "gearshape").font(F.reading).gloveTapTarget()
                        .background(P.surface1, in: Circle())
                }.accessibilityLabel("Settings")
            }
            if let connectionMessage { Text(connectionMessage).font(F.pill).foregroundStyle(P.caution) }
            if !data.connected, data.parking != nil, onAttachRackPhoto != nil {
                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Label(data.photo == nil ? "Attach rack photo" : "Replace rack photo", systemImage: "camera")
                        .foregroundStyle(P.powerDrawAccent)
                }
                .gloveTapTarget()
                .task(id: selectedPhoto) {
                    guard let item = selectedPhoto else { return }
                    let image = try? await item.loadTransferable(type: Data.self)
                    guard !Task.isCancelled else { return }
                    photoLoadFailed = image == nil
                    if let image { onAttachRackPhoto?(image) }
                    selectedPhoto = nil
                }
                if photoLoadFailed || proximity?.lastPhotoError != nil {
                    Text("Couldn’t save this photo. Try another image.").drawerNote()
                }
            }
        }.disabled(data.moving || send == nil)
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
