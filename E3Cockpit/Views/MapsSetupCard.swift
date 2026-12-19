import GoogleMaps
import SwiftUI

/// Map provider, Google key and what the map draws.
struct MapsSetupCard: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing

    @State private var maps = MapsState.shared
    @State private var key = ""
    @State private var editing = false
    @State private var saved = false
    @State private var failed = false
    @State private var showDiagnostics = false
    @AppStorage("maps.mode") private var mode = ReachMode.roundTrip
    @AppStorage("maps.range") private var range = true
    @AppStorage("maps.racks") private var racks = true
    @AppStorage("maps.return") private var includeReturn = false

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xl) {
            provider
            layers
        }
        .onAppear { maps.refresh() }
    }

    private var provider: some View {
        SettingsSection("Maps", footer: footer) {
            SettingsChoice {
                Picker("Map provider", selection: $maps.provider) {
                    Text("Apple Maps").tag(MapProvider.apple)
                    Text("Google Maps").tag(MapProvider.google)
                }
            }
            SettingsRow("key", "Google key",
                        subtitle: maps.hasSavedKey ? (maps.isSDKActive ? "Saved and active" : "Saved") : "Optional") {
                Button { editing.toggle(); key = ""; saved = false; failed = false } label: {
                    SettingsButtonLabel(title: editing ? "Cancel" : (maps.hasSavedKey ? "Change" : "Add"), fill: false)
                }
            }
            if editing { entry }
            if maps.temporaryAppleFallback {
                SettingsAction(icon: "arrow.clockwise", title: "Resume Google Maps", chevron: false) {
                    maps.temporaryAppleFallback = false
                }
            }
            if maps.hasSavedKey {
                SettingsAction(icon: "stethoscope", title: "Google diagnostics",
                               value: showDiagnostics ? "Hide" : "Show", chevron: false) {
                    showDiagnostics.toggle()
                }
                if showDiagnostics { diagnostics }
            }
        }
    }

    private var layers: some View {
        SettingsSection("Map layers") {
            SettingsToggle(icon: "gauge.with.dots.needle.33percent", title: "Riding range",
                           subtitle: "How far your battery reaches", isOn: $range)
            if range {
                SettingsChoice {
                    Picker("Range mode", selection: $mode) {
                        Text("Round trip").tag(ReachMode.roundTrip)
                        Text("One way").tag(ReachMode.oneWay)
                        Text("Keep reserve").tag(ReachMode.reserve)
                    }
                }
            }
            SettingsToggle(icon: "arrow.uturn.backward", title: "Include the ride back", isOn: $includeReturn)
            SettingsToggle(icon: "bicycle", title: "Bike racks", isOn: $racks)
        }
    }

    private var footer: String? {
        if failed { return "Couldn’t save to Keychain. Try again." }
        if maps.needsRestartForNewKey { return "Restart the app once to activate Google Maps." }
        if saved { return "Key saved. Check access in Maps." }
        if editing {
            return "Enable Maps SDK for iOS, Places API (New) and Routes API for bundle ID \(MapsState.installedBundleID)."
        }
        if !MapsState.bundleIDMatchesCanonical && maps.tileStatus == .timedOut {
            return "Tiles didn’t load. Add \(MapsState.installedBundleID) to your Google key’s restrictions."
        }
        return nil
    }

    private var entry: some View {
        VStack(spacing: S.sm) {
            SettingsSecureField(prompt: "Paste Google Maps key", text: $key)
            HStack(spacing: S.sm) {
                Button {
                    let stored = maps.save(key, provideKey: { GMSServices.provideAPIKey($0) })
                    saved = stored
                    failed = !stored
                    if stored { key = ""; editing = false }
                } label: {
                    SettingsButtonLabel(title: "Save and activate", kind: .primary)
                }
                .disabled(MapsConfiguration.resolve(stored: key, bundled: nil) == nil)
                if maps.hasSavedKey {
                    Button {
                        maps.remove()
                        editing = false
                    } label: {
                        SettingsButtonLabel(title: "Remove", fill: false)
                    }
                }
            }
        }
        .padding(.vertical, S.xs)
    }

    private var diagnostics: some View {
        VStack(alignment: .leading, spacing: S.sm) {
            fact("Bundle ID", MapsState.installedBundleID)
            fact("Map tiles", maps.tileStatus.rawValue)
            fact("Places search", maps.placesDiagnostic)
            fact("Directions", maps.routesDiagnostic)
            Button { Task { await runDiagnostics() } } label: {
                SettingsButtonLabel(title: maps.isTestingDiagnostics ? "Testing…" : "Test Google services")
            }
            .disabled(maps.isTestingDiagnostics)
        }
        .padding(.vertical, S.xs)
    }

    private func fact(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(SettingsStyle.detail).foregroundStyle(P.textSecondary)
            Text(value).font(SettingsStyle.detail).textSelection(.enabled)
        }
    }

    private func runDiagnostics() async {
        guard let apiKey = MapsConfiguration.key else { return }
        maps.isTestingDiagnostics = true
        defer { maps.isTestingDiagnostics = false }
        let client = GoogleTripClient(key: apiKey)
        let origin = GeoCoordinate(latitude: 30.6151563, longitude: -96.3428973)
        let dest = GeoCoordinate(latitude: 30.618, longitude: -96.340)
        do {
            let results = try await client.search("Coffee", near: origin, food: false)
            maps.placesDiagnostic = results.isEmpty ? "Responded (0 results)" : "Working"
        } catch {
            maps.placesDiagnostic = error.localizedDescription
        }
        do {
            _ = try await client.path(from: origin, to: dest, walking: false)
            maps.routesDiagnostic = "Working"
        } catch {
            maps.routesDiagnostic = error.localizedDescription
        }
    }
}
