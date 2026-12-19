import SwiftUI

struct SettingsSheet: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @AppStorage("ble.autoConnect") private var autoConnect = true
    @AppStorage("controls.metric") private var metric = false
    @AppStorage("home.left") private var left = true
    @AppStorage("home.right") private var right = true
    @AppStorage("cockpit.awake") private var keepAwake = true
    @AppStorage("home.motion") private var motion = true
    @State private var showImport = false
    @State private var showDeveloper = false

    @State private var hasPairing = false

    private func refreshPairing() {
        hasPairing = (try? KeychainCredentialStore.shared.loadBLEPairing()) != nil
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: S.lg) {
                        QuickJumpStrip(items: [
                            ("connection", "Connection", "antenna.radiowaves.left.and.right"),
                            ("maps", "Maps", "map"),
                            ("copilot", "Copilot", "waveform"),
                            ("voice", "Voice", "speaker.wave.2"),
                            ("gestures", "Cockpit", "speedometer"),
                            ("layers", "Map Layers", "slider.horizontal.3")
                        ]) { id in
                            withAnimation { proxy.scrollTo(id, anchor: .top) }
                        }
                        .padding(.horizontal, -S.lg)

                        SettingsConnectionCard(
                            appState: appState,
                            autoConnect: $autoConnect,
                            showImport: $showImport,
                            hasPairing: hasPairing
                        )
                        .id("connection")

                        MapsSetupCard()
                            .id("maps")

                        SettingsIntegrationsCard()
                            .id("copilot")

                        NavigationAudioSettingsCard {
                            appState.ride.speechCoordinator.previewVoice()
                        }
                        .id("voice")

                        cockpitAndGesturesCard
                            .id("gestures")

                        mapLayersCard
                            .id("layers")

                        SettingsBackupCard {
                            appState.ride.refreshEnergyProfile(in: context)
                        }

                        developerSection
                    }
                    .padding(S.lg)
                }
                .scrollIndicators(.hidden)
            }
            .background(P.canvas.ignoresSafeArea())
            .foregroundStyle(P.textPrimary)
            .font(F.detail)
            .monospacedDigit()
            .buttonStyle(.cockpitPress)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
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
        .animation(DesignSystem.Motion.snappy, value: showDeveloper)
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

    private var cockpitAndGesturesCard: some View {
        VStack(alignment: .leading, spacing: S.md) {
            Label("Cockpit & Gestures", systemImage: "speedometer").font(F.reading)
            Toggle("Keep screen awake", isOn: $keepAwake).tint(P.regen)
            Picker("Distance and speed", selection: $metric) {
                Text("Miles (mph)").tag(false)
                Text("Kilometers (km/h)").tag(true)
            }
            .pickerStyle(.segmented)
            Toggle("Swipe from left for Cockpit", isOn: $left).tint(P.regen)
            Toggle("Swipe from right for Maps", isOn: $right).tint(P.regen)
            Toggle("Animate transitions", isOn: $motion).tint(P.regen)
        }
        .cockpitCard()
    }

    private var mapLayersCard: some View {
        VStack(alignment: .leading, spacing: S.md) {
            Label("Map Layers & Range", systemImage: "slider.horizontal.3").font(F.reading)
            MapLayerToggles()
        }
        .cockpitCard()
    }

    private var developerSection: some View {
        VStack(alignment: .leading, spacing: S.md) {
            DisclosureGroup(isExpanded: $showDeveloper) {
                VStack(alignment: .leading, spacing: S.md) {
                    Button {
                        appState.activeDrawer = .developer
                    } label: {
                        HStack {
                            Label("Register Lab", systemImage: "chevron.left.forwardslash.chevron.right")
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(P.textSecondary)
                        }
                        .gloveTapTarget()
                        .padding(.horizontal, S.md)
                        .background(P.surface2.opacity(0.6), in: RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous))
                    }
                    AdvancedDiagnosticsCard(appState: appState)
                }
                .padding(.top, S.sm)
            } label: {
                Label("Developer", systemImage: "wrench.and.screwdriver")
                    .font(F.detail.bold())
                    .foregroundStyle(P.textSecondary)
            }
            .tint(P.textSecondary)
        }
        .cockpitCard()
    }
}

private struct MapLayerToggles: View {
    @AppStorage("maps.mode") private var mode = ReachMode.roundTrip
    @AppStorage("maps.range") private var range = true
    @AppStorage("maps.racks") private var racks = true
    @AppStorage("maps.return") private var includeReturn = false

    var body: some View {
        Toggle("Include the ride back", isOn: $includeReturn).tint(DesignSystem.Palette.regen)
        Toggle("Show riding range", isOn: $range).tint(DesignSystem.Palette.regen)
        if range {
            Picker("Range mode", selection: $mode) {
                Text("Round trip").tag(ReachMode.roundTrip)
                Text("One way").tag(ReachMode.oneWay)
                Text("Keep reserve").tag(ReachMode.reserve)
            }
            .pickerStyle(.segmented)
        }
        Toggle("Bike racks", isOn: $racks).tint(DesignSystem.Palette.regen)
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
