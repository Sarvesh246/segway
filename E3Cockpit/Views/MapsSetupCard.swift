import SwiftUI

struct MapsSetupCard: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    @State private var key = ""
    @State private var saved = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: S.md) {
            Label("Set up Google Maps", systemImage: "map").font(F.reading)
            Text("Use a key enabled for Maps SDK for iOS, Places and Routes. Your key stays in this phone’s Keychain.")
                .foregroundStyle(P.textSecondary)
            SecureField("Google Maps API key", text: $key)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(S.md).background(P.surface2, in: RoundedRectangle(cornerRadius: DesignSystem.Metrics.controlRadius))
                .onChange(of: key) { _, new in if !new.isEmpty { saved = false } }
            Button {
                guard let value = MapsConfiguration.resolve(stored: key, bundled: nil) else { return }
                do {
                    try KeychainCredentialStore.shared.setString(value, for: .googleMapsAPIKey)
                    key = ""
                    saved = true
                    failed = false
                } catch { failed = true }
            } label: {
                Text("Save key").frame(maxWidth: .infinity).gloveTapTarget()
                    .foregroundStyle(P.canvas).background(P.powerDraw, in: DesignSystem.Metrics.capsule)
            }
            .disabled(MapsConfiguration.resolve(stored: key, bundled: nil) == nil)
            if saved {
                Label("Saved. Quit and reopen E3Cockpit to use the new key.", systemImage: "checkmark.circle")
                    .foregroundStyle(P.regen)
            } else if failed {
                Text("Couldn’t save to Keychain. Try again.").foregroundStyle(P.caution)
            }
        }
        .font(F.detail).cockpitCard()
    }
}
