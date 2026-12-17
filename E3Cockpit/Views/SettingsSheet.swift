import SwiftUI

struct SettingsSheet: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing

    @Bindable var appState: AppState
    @AppStorage("ble.autoConnect") private var autoConnect = true
    @AppStorage("controls.metric") private var metric = false
    @State private var showImport = false

    private var hasPairing: Bool {
        (try? KeychainCredentialStore.shared.loadBLEPairing()) != nil
    }

    var body: some View {
        DrawerLayout(title: "Settings & Setup", moving: appState.ride.data.moving) {
            Section("Scooter Connection") {
                LabeledContent("Status") {
                    Text(statusText)
                        .foregroundStyle(appState.isBLEConnected ? P.regen : P.textSecondary)
                }
                Toggle("Auto-connect when app opens", isOn: $autoConnect)
                    .onChange(of: autoConnect) { _, newValue in
                        appState.bleManager.autoConnectEnabled = newValue
                    }
                Button {
                    showImport = true
                } label: {
                    Label(hasPairing ? "Update pairing link or QR" : "Pair scooter (scan QR or paste link)",
                          systemImage: "qrcode.viewfinder")
                }
                .disabled(appState.bleManager.isConnecting || appState.isBLEConnected)
                if appState.isBLEConnected {
                    Button("Switch to Segway Mobility (5 min pause)") {
                        Task { await appState.releaseToSegwayApp() }
                    }
                    .foregroundStyle(P.powerDrawAccent)
                } else {
                    Button(appState.bleManager.isConnecting ? "Connecting…" : "Connect to scooter") {
                        Task { await appState.connectBLE() }
                    }
                    .foregroundStyle(P.powerDrawAccent)
                    .disabled(appState.bleManager.isConnecting)
                }
                if let err = appState.lastBLEError {
                    Text(err).drawerNote().foregroundStyle(P.caution)
                }
            }.drawerRows()

            Section("Units") {
                Picker("Distance & Speed", selection: $metric) {
                    Text("Miles (mph)").tag(false)
                    Text("Kilometers (km/h)").tag(true)
                }
            }.drawerRows()

            Section {
                MapsSetupCard()
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(DesignSystem.Dashboard.transparent)
            } header: {
                Text("Navigation & Maps")
            }

            Section("Advanced") {
                Button {
                    appState.activeDrawer = .developer
                } label: {
                    HStack {
                        Label("Diagnostics & Register Lab", systemImage: "wrench.and.screwdriver")
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(P.textSecondary)
                    }
                }
            }.drawerRows()
        }
        .sheet(isPresented: $showImport) {
            CredentialImportSheet { _ in
                showImport = false
                Task { await appState.connectBLE() }
            }
        }
    }

    private var statusText: String {
        if appState.isBLEConnected {
            return appState.ride.data.telemetry.isScooterAwake.live == false ? "Standby (Off)" : "Connected"
        }
        return appState.bleManager.isConnecting ? "Connecting…" : "Offline"
    }
}
