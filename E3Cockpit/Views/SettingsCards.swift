import SwiftUI

struct QuickJumpStrip: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics

    static let controlSections: [(id: String, title: String, icon: String)] = [
        ("modes", "Modes", "speedometer"),
        ("lights", "Deck lights", "sparkles"),
        ("tuning", "Tuning", "slider.horizontal.3"),
        ("presets", "Presets", "bolt.badge.checkmark")
    ]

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
            if !hasPairing {
                Text("Use your pairing link or QR code. You can explore maps without pairing.")
                    .drawerNote()
            }
            HStack(spacing: S.sm) {
                if appState.isBLEConnected {
                    Button {
                        Task { await appState.releaseToSegwayApp() }
                    } label: {
                        Text("Pause for Segway Mobility (5 min)")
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
                    Label("Advanced diagnostics", systemImage: "wrench.and.screwdriver")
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
    @State private var geminiKey = ""
    @State private var geminiSaved = false
    @State private var saveFailed = false
    @State private var hasKey = (try? KeychainCredentialStore.shared.string(for: .geminiAPIKey)) != nil
    private var trimmed: String { geminiKey.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func saveKey(remove: Bool = false) {
        guard remove || !trimmed.isEmpty else { return }
        do {
            if remove { try KeychainCredentialStore.shared.delete(.geminiAPIKey) }
            else { try KeychainCredentialStore.shared.setString(trimmed, for: .geminiAPIKey) }
            hasKey = !remove
            geminiSaved = true
            saveFailed = false
        } catch {
            geminiSaved = false
            saveFailed = true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: S.md) {
            Label("Maps & Copilot", systemImage: "map").font(F.reading)
            Picker("Map Provider", selection: $maps.provider) {
                Text("Apple Maps (Default)").tag(MapProvider.apple)
                Text("Google Maps").tag(MapProvider.google)
            }
            .pickerStyle(.segmented)

            SecureField(hasKey ? "Replace saved Gemini key" : "Optional Gemini API key", text: $geminiKey)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(S.md).background(P.surface2, in: RoundedRectangle(cornerRadius: M.controlRadius))
                .privacySensitive()
                .onSubmit { saveKey() }
                .onChange(of: geminiKey) { _, _ in geminiSaved = false; saveFailed = false }
            HStack {
                Button("Save key") { saveKey() }
                    .foregroundStyle(P.powerDrawAccent).gloveTapTarget().disabled(trimmed.isEmpty)
                Spacer()
                if hasKey {
                    Button("Remove key") {
                        saveKey(remove: true)
                        if !saveFailed { geminiKey = "" }
                    }.foregroundStyle(P.caution).gloveTapTarget()
                }
            }
            if saveFailed {
                Text("Couldn’t update the key. Unlock your phone and try again.").drawerNote()
            } else if geminiSaved && hasKey {
                Text("Gemini key saved in Keychain.").drawerNote()
            }
        }
        .cockpitCard()
    }
}
