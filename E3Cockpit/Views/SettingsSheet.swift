import SwiftUI

struct SettingsSheet: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing

    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("controls.metric") private var metric = false
    @AppStorage("home.left") private var left = true
    @AppStorage("home.right") private var right = true
    @AppStorage("cockpit.awake") private var keepAwake = true
    @AppStorage("home.motion") private var motion = true
    @State private var showImport = false
    @State private var hasPairing = false

    private func refreshPairing() {
        hasPairing = (try? KeychainCredentialStore.shared.loadBLEPairing()) != nil
    }

    private static let jumps: [(id: String, title: String, icon: String)] = [
        ("connection", "Connection", "antenna.radiowaves.left.and.right"),
        ("copilot", "Copilot", "waveform"),
        ("maps", "Maps", "map"),
        ("voice", "Voice", "speaker.wave.2"),
        ("safety", "Safety", "shield"),
        ("riding", "Riding", "speedometer"),
        ("data", "Data", "externaldrive")
    ]

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: S.xl) {
                        SettingsConnectionCard(appState: appState, showImport: $showImport, hasPairing: hasPairing)
                            .id("connection")
                        SettingsIntegrationsCard().id("copilot")
                        MapsSetupCard().id("maps")
                        NavigationAudioSettingsCard {
                            appState.ride.speechCoordinator.previewVoice()
                        }
                        .id("voice")
                        SettingsSafetyCard(appState: appState).id("safety")
                        riding.id("riding")
                        SettingsBackupCard {
                            appState.ride.refreshEnergyProfile(in: context)
                        }
                        .id("data")
                        AdvancedDiagnosticsCard(appState: appState)
                    }
                    .padding(.horizontal, S.lg).padding(.top, S.sm).padding(.bottom, S.xxl)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
                // Pinned, so any section is one tap away from anywhere.
                .safeAreaInset(edge: .top, spacing: 0) {
                    QuickJumpStrip(items: Self.jumps) { id in
                        withAnimation(reduceMotion ? nil : DesignSystem.Motion.navigation) {
                            proxy.scrollTo(id, anchor: .top)
                        }
                    }
                    .padding(.bottom, S.xs)
                    .background(P.canvas)
                }
            }
            .background(P.canvas.ignoresSafeArea())
            .foregroundStyle(P.textPrimary)
            .font(SettingsStyle.title)
            .monospacedDigit()
            .buttonStyle(.cockpitPress)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(P.canvas, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .obsidianSheetChrome()
        .tint(P.powerDrawAccent)
        .onAppear { refreshPairing() }
        .onChange(of: showImport) { _, _ in refreshPairing() }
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

    private var riding: some View {
        SettingsSection("Riding") {
            SettingsChoice("Units") {
                Picker("Distance and speed", selection: $metric) {
                    Text("Miles").tag(false)
                    Text("Kilometers").tag(true)
                }
            }
            SettingsToggle(icon: "sun.max", title: "Keep screen awake", subtitle: "While Cockpit is open",
                           isOn: $keepAwake)
            SettingsToggle(icon: "arrow.right.to.line", title: "Swipe from left", subtitle: "Opens Cockpit",
                           isOn: $left)
            SettingsToggle(icon: "arrow.left.to.line", title: "Swipe from right", subtitle: "Opens Maps",
                           isOn: $right)
            SettingsToggle(icon: "wand.and.stars", title: "Animate transitions", isOn: $motion)
        }
    }
}

struct MapPreferences: View {
    var hasGrades = false
    @AppStorage("maps.mode") private var mode = ReachMode.roundTrip
    @AppStorage("maps.range") private var range = true
    @AppStorage("maps.corridor") private var corridor = false
    @AppStorage("maps.racks") private var racks = true
    @AppStorage("maps.grades") private var grades = false
    @AppStorage("maps.return") private var includeReturn = false
    @State private var maps = MapsState.shared

    var body: some View {
        Section("Navigation") {
            Toggle("Include the ride back", isOn: $includeReturn)
            Toggle("Show riding range", isOn: $range)
            if range {
                Picker("Range estimate", selection: $mode) {
                    Text("One way").tag(ReachMode.oneWay)
                    Text("Round trip").tag(ReachMode.roundTrip)
                    Text("Keep reserve").tag(ReachMode.reserve)
                }
            }
        }.drawerRows()
        Section("Map layers") {
            Toggle("Bike racks", isOn: $racks)
            if hasGrades { Toggle("Steep grades", isOn: $grades) }
            Picker("Map provider", selection: $maps.provider) {
                Text("Apple Maps").tag(MapProvider.apple)
                Text("Google Maps").tag(MapProvider.google)
            }
            if maps.provider == .google && !maps.usesGoogle {
                Text(maps.needsRestartForNewKey ? "Using Apple Maps until you restart the app." :
                    "Using Apple Maps until you add a Google Maps key in Settings.").drawerNote()
            }
            if maps.usesGoogle {
                Toggle("Search along route", isOn: $corridor)
            }
        }.drawerRows()
    }
}
