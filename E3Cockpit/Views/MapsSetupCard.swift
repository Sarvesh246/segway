import GoogleMaps
import SwiftUI

struct MapsSetupCard: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing

    @State private var maps = MapsState.shared
    @State private var key = ""
    @State private var editing = false
    @State private var saved = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: S.md) {
            HStack {
                Label("Google Maps", systemImage: "map").font(F.reading)
                Spacer()
                Text(maps.hasSavedKey ? "Saved" : "Optional")
                    .font(F.pill)
                    .foregroundStyle(maps.isSDKActive ? P.regen : P.textSecondary)
            }

            if maps.hasSavedKey && !editing {
                Text("Saved in Keychain. Installed Bundle ID: \(MapsState.installedBundleID)")
                    .foregroundStyle(MapsState.bundleIDMatchesCanonical ? P.textSecondary : P.caution)
                if !MapsState.bundleIDMatchesCanonical {
                    Text("Sideloading changed the bundle ID from com.e3cockpit.app. Add \(MapsState.installedBundleID) to your Google API key’s iOS restrictions.")
                        .font(F.pill).foregroundStyle(P.caution)
                }
                if maps.needsRestartForNewKey {
                    Text("Key saved — restart app once to activate Google Maps.")
                        .foregroundStyle(P.caution)
                }
                if maps.temporaryAppleFallback {
                    Button("Resume Google Maps") { maps.temporaryAppleFallback = false }
                        .foregroundStyle(P.powerDrawAccent)
                }
                diagnosticsSection
                HStack(spacing: S.sm) {
                    Button("Replace key") {
                        saved = false
                        failed = false
                        editing = true
                    }
                    .foregroundStyle(P.powerDrawAccent)
                    Spacer()
                    Button("Remove key") {
                        maps.remove()
                        saved = false
                        editing = true
                    }
                    .foregroundStyle(P.caution)
                }
            } else {
                Text("Apple Maps works without a key. For Google planning, enable Maps SDK for iOS, Places API (New) and Routes API (Bundle ID: \(MapsState.installedBundleID)).")
                    .foregroundStyle(P.textSecondary)
                SecureField("Google Maps API key (AIza…)", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(S.md).background(P.surface2, in: RoundedRectangle(cornerRadius: DesignSystem.Metrics.controlRadius))
                    .onChange(of: key) { _, new in if !new.isEmpty { saved = false; failed = false } }
                HStack(spacing: S.sm) {
                    Button {
                        if maps.save(key, provideKey: { GMSServices.provideAPIKey($0) }) {
                            key = ""
                            saved = true
                            failed = false
                            editing = false
                        } else {
                            failed = true
                        }
                    } label: {
                        Text("Save & activate").frame(maxWidth: .infinity).gloveTapTarget()
                            .foregroundStyle(P.canvas).background(P.powerDraw, in: DesignSystem.Metrics.capsule)
                    }
                    .disabled(MapsConfiguration.resolve(stored: key, bundled: nil) == nil)
                    if maps.hasSavedKey {
                        Button("Cancel") {
                            key = ""
                            editing = false
                        }
                        .foregroundStyle(P.textSecondary)
                        .gloveTapTarget()
                    }
                }
                if saved && maps.needsRestartForNewKey {
                    Label("Key saved — restart app once to activate Google Maps.", systemImage: "checkmark.circle")
                        .foregroundStyle(P.regen)
                } else if saved {
                    Label("Key saved. Check access in Maps.", systemImage: "checkmark.circle")
                        .foregroundStyle(P.regen)
                } else if failed {
                    Text("Couldn’t save to Keychain. Try again.").foregroundStyle(P.caution)
                }
            }
        }
        .font(F.detail).cockpitCard()
        .buttonStyle(.borderless)
        .onAppear { maps.refresh() }
    }

    private var diagnosticsSection: some View {
        VStack(alignment: .leading, spacing: S.xs) {
            Text("Map tiles: \(maps.tileStatus.rawValue)").font(F.pill).foregroundStyle(P.textSecondary)
            Text("Search (Places): \(maps.placesDiagnostic)").font(F.pill).foregroundStyle(P.textSecondary)
            Text("Directions (Routes): \(maps.routesDiagnostic)").font(F.pill).foregroundStyle(P.textSecondary)
            Button(maps.isTestingDiagnostics ? "Testing…" : "Test Google services") {
                Task { await runDiagnostics() }
            }
            .disabled(maps.isTestingDiagnostics)
            .foregroundStyle(P.powerDrawAccent)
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
