import SwiftUI

struct QuickJumpStrip: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics

    let items: [(id: String, title: String, icon: String)]
    let onSelect: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: S.sm) {
                ForEach(items, id: \.id) { item in
                    Button { onSelect(item.id) } label: {
                        Label(item.title, systemImage: item.icon)
                            .font(F.pill)
                            .padding(.horizontal, S.md)
                            .padding(.vertical, S.sm)
                            .background(P.surface1, in: M.capsule)
                            .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, S.lg)
        }
    }
}

struct SettingsConnectionCard: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics

    @Bindable var appState: AppState
    @Binding var autoConnect: Bool
    @Binding var showImport: Bool
    @AppStorage("proximity.rssiThreshold") private var rssiThreshold = -72.0
    let hasPairing: Bool

    private var statusText: String {
        if appState.isBLEConnected {
            return appState.ride.data.telemetry.isScooterAwake.live == false ? "Standby (Off)" : "Connected"
        }
        return appState.bleManager.isConnecting ? "Connecting…" : "Offline"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: S.md) {
            HStack {
                Label("Connection & Security", systemImage: "antenna.radiowaves.left.and.right")
                    .font(F.reading)
                Spacer()
                Text(statusText)
                    .font(F.pill)
                    .foregroundStyle(appState.isBLEConnected ? P.regen : P.textSecondary)
            }
            Toggle("Auto-connect when app opens", isOn: $autoConnect)
                .tint(P.regen)
                .onChange(of: autoConnect) { _, newValue in
                    appState.bleManager.autoConnectEnabled = newValue
                    if newValue { Task { await appState.autoConnectIfReady() } }
                    else { appState.bleManager.cancelAutoReconnect() }
                }
            VStack(alignment: .leading, spacing: S.xs) {
                HStack {
                    Text("Proximity Unlock RSSI")
                    Spacer()
                    Text("\(Int(rssiThreshold)) dBm").foregroundStyle(P.textSecondary)
                }
                Slider(value: $rssiThreshold, in: -90 ... -50, step: 2)
                    .tint(P.powerDrawAccent)
            }
            HStack(spacing: S.sm) {
                if appState.isBLEConnected {
                    Button {
                        Task { await appState.releaseToSegwayApp() }
                    } label: {
                        Text("Release to Segway App")
                            .frame(maxWidth: .infinity).gloveTapTarget()
                            .foregroundStyle(P.canvas).background(P.powerDrawAccent, in: M.capsule)
                    }
                } else {
                    Button {
                        if hasPairing { Task { await appState.connectBLE() } }
                        else { showImport = true }
                    } label: {
                        Text(appState.bleManager.isConnecting ? "Connecting…" : (hasPairing ? "Connect" : "Pair Scooter"))
                            .frame(maxWidth: .infinity).gloveTapTarget()
                            .foregroundStyle(P.canvas).background(P.powerDraw, in: M.capsule)
                    }
                    .disabled(appState.bleManager.isConnecting)
                }
                Button { showImport = true } label: {
                    Image(systemName: "qrcode.viewfinder")
                        .gloveTapTarget()
                        .background(P.surface2, in: Circle())
                }
                .disabled(appState.bleManager.isConnecting || appState.isBLEConnected)
                .accessibilityLabel("Update pairing link or QR")
            }
            Button {
                appState.activeDrawer = .developer
            } label: {
                HStack {
                    Label("Register Lab & Diagnostics", systemImage: "wrench.and.screwdriver")
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(P.textSecondary)
                }
                .gloveTapTarget()
            }
            if let err = appState.lastBLEError {
                Text(err).font(F.pill).foregroundStyle(P.caution)
            }
        }
        .cockpitCard()
    }
}

struct SettingsIntegrationsCard: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics

    @State private var maps = MapsState.shared
    @AppStorage("charge.guard") private var chargeGuard = false
    @AppStorage("datebook.sync") private var datebookSync = true
    @State private var geminiKey = (try? KeychainCredentialStore.shared.string(for: .geminiAPIKey)) ?? ""
    @State private var geminiSaved = false

    var body: some View {
        VStack(alignment: .leading, spacing: S.md) {
            Label("Maps, AI & Integrations", systemImage: "map").font(F.reading)
            Picker("Map Provider", selection: $maps.provider) {
                Text("Apple Maps (Default)").tag(MapProvider.apple)
                Text("Google Maps").tag(MapProvider.google)
            }
            .pickerStyle(.segmented)

            SecureField("Gemini AI Studio API Key", text: $geminiKey)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(S.md).background(P.surface2, in: RoundedRectangle(cornerRadius: M.controlRadius))
                .onSubmit {
                    let trimmed = geminiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        try? KeychainCredentialStore.shared.setString(trimmed, for: .geminiAPIKey)
                        geminiSaved = true
                    }
                }
            if geminiSaved {
                Text("Gemini key saved in Keychain.").font(F.pill).foregroundStyle(P.regen)
            }
            Toggle("Datebook Schedule Sync", isOn: $datebookSync).tint(P.regen)
            Toggle("80% Charge Guard Webhook", isOn: $chargeGuard).tint(P.regen)
        }
        .cockpitCard()
    }
}
