import SwiftUI

struct QuickJumpStrip: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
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
                            .font(SettingsStyle.button)
                            .padding(.horizontal, S.md)
                            .frame(minHeight: 36)
                            .background(P.surface1, in: M.capsule)
                            .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
                            // The pill is compact; the touch area stays comfortable.
                            .padding(.vertical, S.xs)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.cockpitPress)
                }
            }
            .padding(.horizontal, S.lg)
        }
    }
}

struct SettingsConnectionCard: View {
    private typealias P = DesignSystem.Palette

    @Bindable var appState: AppState
    @Binding var showImport: Bool
    let hasPairing: Bool
    @AppStorage("ble.autoConnect") private var autoConnect = true
    @AppStorage("ble.proximityUnlock") private var proximityUnlock = false
    @AppStorage("ble.proximityDistance") private var proximityDistance = 1.0

    private var statusText: String {
        if appState.isBLEConnected {
            return appState.ride.data.telemetry.isScooterAwake.live == false ? "Connected · Standby" : "Connected"
        }
        if appState.bleManager.isConnecting { return "Connecting…" }
        return hasPairing ? "Offline" : "Not paired yet"
    }

    var body: some View {
        SettingsSection("Connection", footer: footer) {
            SettingsRow("scooter", "Segway E3 Pro", subtitle: statusText,
                        tint: appState.isBLEConnected ? P.regen : P.textPrimary) {
                if !appState.isBLEConnected {
                    Button {
                        if hasPairing { Task { await appState.connectBLE() } } else { showImport = true }
                    } label: {
                        SettingsButtonLabel(title: hasPairing ? "Connect" : "Pair", kind: .primary, fill: false)
                    }
                    .disabled(appState.bleManager.isConnecting)
                }
            }
            if appState.isReleasePaused, let until = appState.releasePauseUntil {
                SettingsRow("pause.circle", "Paused for Segway Mobility", tint: P.caution) {
                    Text(timerInterval: Date()...max(Date(), until), countsDown: true)
                        .font(SettingsStyle.title).foregroundStyle(P.textSecondary)
                    Button { Task { await appState.resumeFromSegwayPause() } } label: {
                        SettingsButtonLabel(title: "Resume", fill: false)
                    }
                }
            }
            if appState.isBLEConnected {
                SettingsAction(icon: "pause.circle", title: "Pause for Segway Mobility",
                               subtitle: "Frees the connection for 5 minutes", chevron: false) {
                    Task { await appState.releaseToSegwayApp() }
                }
            } else if hasPairing {
                // Unpaired, the Pair button above already opens this.
                SettingsAction(icon: "qrcode.viewfinder", title: "Replace pairing") { showImport = true }
                    .disabled(appState.bleManager.isConnecting)
            }
            SettingsToggle(icon: "bolt.horizontal", title: "Connect automatically", subtitle: "When the app opens",
                           isOn: $autoConnect)
                .onChange(of: autoConnect) { _, newValue in
                    appState.bleManager.autoConnectEnabled = newValue
                    if newValue { Task { await appState.autoConnectIfReady() } }
                    else { appState.bleManager.cancelAutoReconnect() }
                }
            SettingsToggle(icon: "lock.open", title: "Proximity unlock",
                           subtitle: "When your phone is near", isOn: $proximityUnlock)
            if proximityUnlock {
                VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                    HStack {
                        Text("Unlock range").font(SettingsStyle.title)
                        Spacer()
                        Text("\(proximityDistance, format: .number.precision(.fractionLength(1))) m")
                            .foregroundStyle(P.textSecondary)
                    }
                    Slider(value: $proximityDistance, in: 0.5...5.0, step: 0.5) { Text("Unlock range") }
                }
            }
        }
    }

    private var footer: String? {
        if let error = appState.lastBLEError { return error }
        if proximityUnlock {
            return "Signal strength is only a rough distance guess, and walls or pockets can fool it. Don’t rely on it where someone could take the scooter. Works only while Segway + is open."
        }
        return hasPairing ? nil : "You can explore maps without pairing."
    }
}

struct SettingsIntegrationsCard: View {
    private typealias P = DesignSystem.Palette

    @State private var geminiKey = ""
    @State private var replacing = false
    @State private var saveFailed = false
    @State private var checking = false
    @State private var checkResult: String?
    @State private var maskedKey: String? = {
        guard let stored = try? KeychainCredentialStore.shared.string(for: .geminiAPIKey), !stored.isEmpty else { return nil }
        return Self.mask(stored)
    }()
    private var trimmed: String { geminiKey.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func mask(_ key: String) -> String { "\(key.prefix(4))••••" }

    private func testConnection() {
        guard let key = try? KeychainCredentialStore.shared.string(for: .geminiAPIKey), !key.isEmpty else { return }
        checking = true
        checkResult = nil
        Task {
            checkResult = await GeminiConnectionCheck.run(apiKey: key)
            checking = false
        }
    }

    private func saveKey(remove: Bool = false) {
        guard remove || !trimmed.isEmpty else { return }
        checkResult = nil
        do {
            if remove {
                try KeychainCredentialStore.shared.delete(.geminiAPIKey)
                maskedKey = nil
            } else {
                try KeychainCredentialStore.shared.setString(trimmed, for: .geminiAPIKey)
                maskedKey = Self.mask(trimmed)
            }
            geminiKey = ""
            replacing = false
            saveFailed = false
        } catch {
            saveFailed = true
        }
    }

    var body: some View {
        SettingsSection("Copilot", footer: saveFailed
            ? "Couldn’t update the key. Unlock your phone and try again."
            : "With a Gemini key, your questions and what’s needed to answer them (battery, location, trips) go to Google. Without one, Copilot stays on this iPhone.") {
            SettingsRow("key", "Gemini key", subtitle: maskedKey.map { "Saved · \($0)" } ?? "Not set") {
                if maskedKey != nil {
                    Button { replacing.toggle(); geminiKey = "" } label: {
                        SettingsButtonLabel(title: replacing ? "Cancel" : "Change", fill: false)
                    }
                }
            }
            if maskedKey == nil || replacing {
                HStack(spacing: DesignSystem.Spacing.sm) {
                    SettingsSecureField(prompt: "Paste API key", text: $geminiKey)
                        .onSubmit { saveKey() }
                    Button { saveKey() } label: {
                        SettingsButtonLabel(title: "Save", kind: .primary, fill: false)
                    }
                    .disabled(trimmed.isEmpty)
                }
            }
            if maskedKey != nil {
                SettingsAction(icon: "checkmark.seal", title: checking ? "Testing…" : "Test connection",
                               subtitle: checkResult, chevron: false) { testConnection() }
                    .disabled(checking)
            }
            if replacing {
                SettingsAction(icon: "trash", title: "Remove key", tint: P.caution, chevron: false) {
                    saveKey(remove: true)
                }
            }
        }
    }
}
