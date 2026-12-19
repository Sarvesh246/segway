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
                            .gloveTapTarget()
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
            if appState.isReleasePaused, let until = appState.releasePauseUntil {
                HStack {
                    (Text("Paused for Segway Mobility · ") + Text(timerInterval: Date()...max(Date(), until), countsDown: true))
                        .font(F.pill).foregroundStyle(P.caution)
                    Spacer()
                    Button { Task { await appState.resumeFromSegwayPause() } } label: {
                        Text("Resume now").font(F.detail).foregroundStyle(P.powerDrawAccent).gloveTapTarget()
                    }
                }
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

    @AppStorage("ble.proximityUnlock") private var proximityUnlockEnabled = false
    @AppStorage("ble.proximityDistance") private var proximityDistance = 1.0
    @State private var geminiKey = ""
    @State private var geminiSaved = false
    @State private var saveFailed = false
    @State private var checking = false
    @State private var checkResult: String?
    @State private var maskedKey: String? = {
        guard let stored = try? KeychainCredentialStore.shared.string(for: .geminiAPIKey), !stored.isEmpty else { return nil }
        return Self.mask(stored)
    }()
    private var hasKey: Bool { maskedKey != nil }
    private var trimmed: String { geminiKey.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func mask(_ key: String) -> String {
        let prefix = String(key.prefix(4))
        return "\(prefix)••••••"
    }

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
                geminiSaved = false
            } else {
                try KeychainCredentialStore.shared.setString(trimmed, for: .geminiAPIKey)
                maskedKey = Self.mask(trimmed)
                geminiKey = ""
                geminiSaved = true
            }
            saveFailed = false
        } catch {
            geminiSaved = false
            saveFailed = true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: S.md) {
            Label("Copilot & unlock", systemImage: "waveform").font(F.reading)
            Text("Optional. With a Gemini key, your questions and the details needed to answer them (battery, location, trips) are sent to Google. Without one, Copilot stays on this iPhone.")
                .drawerNote()

            if let maskedKey {
                HStack(spacing: S.xs) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(P.regen)
                    Text("Saved in Keychain").font(F.pill).foregroundStyle(P.regen)
                    Spacer()
                    Text(maskedKey).font(F.pill.monospacedDigit()).foregroundStyle(P.textSecondary)
                }
            }

            SecureField(hasKey ? "Replace saved Gemini key" : "Optional Gemini API key", text: $geminiKey)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(S.md).background(P.surface2, in: RoundedRectangle(cornerRadius: M.controlRadius))
                .privacySensitive()
                .onSubmit { saveKey() }
                .onChange(of: geminiKey) { _, new in
                    if !new.isEmpty { geminiSaved = false }
                    saveFailed = false
                }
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
            if hasKey {
                Button(checking ? "Testing…" : "Test connection") { testConnection() }
                    .foregroundStyle(P.powerDrawAccent).gloveTapTarget().disabled(checking)
                if let checkResult { Text(checkResult).drawerNote().textSelection(.enabled) }
            }
            if saveFailed {
                Text("Couldn’t update the key. Unlock your phone and try again.").drawerNote()
            } else if geminiSaved && hasKey {
                Text("Gemini key saved. Copilot uses it for your next question.").drawerNote()
            }

            Divider()
            Toggle("Proximity Unlock", isOn: $proximityUnlockEnabled)
                .tint(P.regen)
            if proximityUnlockEnabled {
                Label("Unlocks from Bluetooth signal strength, which is only a rough distance guess. Walls and pockets can fool it, so don’t rely on it where someone could take the scooter. Works only while Segway + is open.",
                      systemImage: "exclamationmark.shield")
                    .font(F.pill).foregroundStyle(P.caution)
                HStack {
                    Text("Unlock range")
                    Spacer()
                    Text("\(proximityDistance, format: .number.precision(.fractionLength(1))) m")
                        .foregroundStyle(P.textSecondary)
                }
                Slider(value: $proximityDistance, in: 0.5...5.0, step: 0.5) { Text("Unlock range") }
            }
        }
        .cockpitCard()
    }
}
