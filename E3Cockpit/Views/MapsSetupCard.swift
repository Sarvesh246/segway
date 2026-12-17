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
                Text("Saved in Keychain. Google must authorize this app separately for maps, places and routes.")
                    .foregroundStyle(P.textSecondary)
                if maps.needsRestartForNewKey {
                    Text("Key saved — restart app once to activate Google Maps.")
                        .foregroundStyle(P.caution)
                }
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
                Text("Apple Maps works without a key. For Google planning and Copilot, enable Maps SDK for iOS, Places API (New) and Routes API (Bundle ID: com.e3cockpit.app).")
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
}
