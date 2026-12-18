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
    @State private var showBundleInfo = false

    var body: some View {
        VStack(alignment: .leading, spacing: S.md) {
            HStack {
                Label("Google Maps", systemImage: "map").font(F.reading)
                Spacer()
                if maps.hasSavedKey {
                    Label(maps.isSDKActive ? "Key saved" : "Saved", systemImage: "checkmark.circle.fill")
                        .font(F.pill)
                        .foregroundStyle(maps.isSDKActive ? P.regen : P.textSecondary)
                } else {
                    Text("Using Apple Maps")
                        .font(F.pill)
                        .foregroundStyle(P.textSecondary)
                }
            }

            Picker("Map provider", selection: $maps.provider) {
                Text("Apple Maps (Default)").tag(MapProvider.apple)
                Text("Google Maps").tag(MapProvider.google)
            }
            .pickerStyle(.segmented)

            if maps.hasSavedKey && !editing {
                if maps.needsRestartForNewKey {
                    Text("Restart app once to activate Google Maps.")
                        .font(F.pill).foregroundStyle(P.caution)
                } else if !MapsState.bundleIDMatchesCanonical && maps.tileStatus == .timedOut {
                    Text("Tile loading failed — add \(MapsState.installedBundleID) to your Google API key restrictions.")
                        .font(F.pill).foregroundStyle(P.caution)
                }
                if maps.temporaryAppleFallback {
                    Button { maps.temporaryAppleFallback = false } label: {
                        Text("Resume Google Maps").gloveTapTarget()
                    }
                        .foregroundStyle(P.powerDrawAccent)
                }
                DisclosureGroup("Diagnostics & Bundle Info", isExpanded: $showBundleInfo) {
                    VStack(alignment: .leading, spacing: S.xs) {
                        Text("Bundle ID: \(MapsState.installedBundleID)").font(F.pill).foregroundStyle(P.textSecondary)
                        diagnosticsSection
                    }
                    .padding(.top, S.xs)
                }
                .font(F.pill)
                .foregroundStyle(P.textSecondary)
                HStack(spacing: S.sm) {
                    Button {
                        saved = false
                        failed = false
                        editing = true
                    } label: {
                        Text("Replace key").gloveTapTarget()
                    }
                    .foregroundStyle(P.powerDrawAccent)
                    Spacer()
                    Button {
                        maps.remove()
                        saved = false
                        editing = true
                    } label: {
                        Text("Remove key").gloveTapTarget()
                    }
                    .foregroundStyle(P.caution)
                }
            } else {
                Text("Apple Maps works without a key. For Google planning, enable Maps SDK for iOS, Places API (New) and Routes API (Bundle ID: \(MapsState.installedBundleID)).")
                    .foregroundStyle(P.textSecondary)
                SecureField("Google Maps API key (AIza…)", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .privacySensitive()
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
