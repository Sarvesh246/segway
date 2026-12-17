import SwiftUI

struct SettingsSheet: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing

    @Bindable var appState: AppState
    @AppStorage("ble.autoConnect") private var autoConnect = true
    @AppStorage("controls.metric") private var metric = false
    @AppStorage("home.left") private var left = true
    @AppStorage("home.right") private var right = true
    @AppStorage("cockpit.awake") private var keepAwake = true
    @AppStorage("home.motion") private var motion = true
    @State private var showImport = false

    private var hasPairing: Bool {
        (try? KeychainCredentialStore.shared.loadBLEPairing()) != nil
    }

    var body: some View {
        DrawerLayout(title: "Settings", moving: appState.ride.data.moving) {
            Section("Home gestures") {
                Toggle("Swipe from left for Cockpit", isOn: $left)
                Toggle("Swipe from right for Maps", isOn: $right)
                Toggle("Animate transitions", isOn: $motion)
                Text("Start at the edge of the home screen and swipe inward.").drawerNote()
            }.drawerRows()
            Section("Cockpit") {
                Toggle("Keep screen awake", isOn: $keepAwake)
                Picker("Distance and speed", selection: $metric) {
                    Text("Miles (mph)").tag(false)
                    Text("Kilometers (km/h)").tag(true)
                }
            }.drawerRows()
            MapPreferences()

            Section("Scooter Connection") {
                LabeledContent("Status") {
                    Text(statusText)
                        .foregroundStyle(appState.isBLEConnected ? P.regen : P.textSecondary)
                }
                Toggle("Auto-connect when app opens", isOn: $autoConnect)
                    .onChange(of: autoConnect) { _, newValue in
                        appState.bleManager.autoConnectEnabled = newValue
                        if newValue { Task { await appState.autoConnectIfReady() } }
                        else { appState.bleManager.cancelAutoReconnect() }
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
                        if hasPairing { Task { await appState.connectBLE() } }
                        else { showImport = true }
                    }
                    .foregroundStyle(P.powerDrawAccent)
                    .disabled(appState.bleManager.isConnecting)
                }
                if let err = appState.lastBLEError {
                    Text(err).drawerNote().foregroundStyle(P.caution)
                }
            }.drawerRows()

            Section {
                MapsSetupCard()
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(DesignSystem.Dashboard.transparent)
            } header: {
                Text("Optional Google services")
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
        .sheet(isPresented: Binding(
            get: { appState.bleManager.showingChoices }, set: { appState.bleManager.showingChoices = $0 }
        )) {
            NearbyScooters(appState: appState)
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

struct MapPreferences: View {
    var hasGrades = false
    @AppStorage("maps.mode") private var mode = ReachMode.roundTrip
    @AppStorage("maps.range") private var range = false
    @AppStorage("maps.corridor") private var corridor = false
    @AppStorage("maps.racks") private var racks = true
    @AppStorage("maps.grades") private var grades = false
    @AppStorage("maps.google") private var google = false
    @AppStorage("maps.return") private var includeReturn = false

    var body: some View {
        Section("Navigation") {
            Toggle("Include the ride back", isOn: $includeReturn)
            Toggle("Show battery range", isOn: $range)
            if range {
                Picker("Range estimate", selection: $mode) {
                    Text("One way").tag(ReachMode.oneWay)
                    Text("Round trip").tag(ReachMode.roundTrip)
                    Text("Keep reserve").tag(ReachMode.reserve)
                }
                Text("Range needs a live scooter battery reading and your location.").drawerNote()
            }
        }.drawerRows()
        Section("Map layers") {
            Toggle("Bike racks", isOn: $racks)
            if hasGrades { Toggle("Steep grades", isOn: $grades) }
            Text("Shows nearby racks from saved locations and the Texas A&M campus map.").drawerNote()
            if MapsState.shared.hasSavedKey {
                Toggle("Google map for planning", isOn: $google)
                if google {
                    Toggle("Search along route", isOn: $corridor)
                    Text("If tiles don’t load, turn off Google map to use Apple Maps.").drawerNote()
                }
            }
        }.drawerRows()
    }
}
