import SwiftUI
import Security

/// Keep webhook credentials out of UserDefaults and device backups.
private enum ShortcutEndpoint {
    static var key: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "E3Cockpit.Charging", kSecAttrAccount as String: "shortcut"]
    }

    static func read() -> String? {
        var query = key
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ string: String) -> Bool {
        let attributes: [String: Any] = [
            kSecValueData as String: Data(string.utf8),
            // Readable after the first unlock so a locked phone can still stop charging.
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let result = SecItemUpdate(key as CFDictionary, attributes as CFDictionary)
        if result == errSecItemNotFound {
            return SecItemAdd(key.merging(attributes) { _, new in new } as CFDictionary, nil) == errSecSuccess
        }
        return result == errSecSuccess
    }

    static func valid(_ string: String) -> Bool {
        guard let url = URL(string: string, encodingInvalidCharacters: false) else { return false }
        return url.scheme?.lowercased() == "https" && url.host?.isEmpty == false
            && url.user == nil && url.password == nil && url.fragment == nil
    }
}

struct ChargingSettings: View {
    let ride: CockpitRide
    @AppStorage("charge.awake") private var awake = false
    @AppStorage("charge.guard") private var enabled = false
    @State private var endpoint = ""
    @State private var saved = ""
    @State private var failed = false

    var body: some View {
        Section("Charging options") {
            if ride.data.charging == nil {
                Text("Plug-in detection isn’t available from this scooter yet, so charge alerts and the guard can’t start on their own.")
                    .drawerNote()
            }
            Toggle("Keep screen awake while charging", isOn: $awake)
            Text("Prevents auto-lock while plugged in and connected.").drawerNote()
            DisclosureGroup("Smart Plug Automation (Apple Shortcuts)") {
                SecureField("HTTPS webhook URL", text: $endpoint)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .privacySensitive().disabled(enabled)
                Button("Save webhook") {
                    failed = !ShortcutEndpoint.save(endpoint)
                    if !failed {
                        saved = endpoint
                    }
                }.disabled(!ShortcutEndpoint.valid(endpoint) || saved == endpoint || enabled)
                if failed { Text("Couldn’t save to Keychain.").foregroundStyle(DesignSystem.Palette.critical) }
                Toggle("80% Smart Charge Guard", isOn: $enabled)
                    .disabled(!enabled && (saved.isEmpty || saved != endpoint))
                Text("Sends a POST request when the battery reaches 80% while Segway + is open and the scooter is parked. A failed request is retried up to three times.")
                    .drawerNote()
                if let status = ride.webhookStatus {
                    Text(status).drawerNote()
                }
            }
        }
        .drawerRows()
        .onChange(of: enabled) { _, on in
            if on { Task { await ChargingGuardService.requestNotificationPermission() } }
        }
        .onAppear {
            saved = ShortcutEndpoint.read() ?? ""
            endpoint = saved
        }
    }
}

struct ChargingMonitor: ViewModifier {
    let ride: CockpitRide
    @Environment(\.scenePhase) private var phase
    @AppStorage("charge.guard") private var enabled = false
    @AppStorage("charge.awake") private var awake = false

    func body(content: Content) -> some View {
        content
            .task(id: "\(ride.data.connected)-\(ride.data.activeCharge != nil)-\(ride.data.stopped)-\(ride.data.telemetry.stateOfChargePercent.live ?? -1)-\(enabled)-\(awake)-\(phase == .active)") {
                await ride.chargingGuard.evaluate(
                    ride: ride,
                    guardEnabled: enabled,
                    alwaysOnEnabled: awake,
                    isSceneActive: phase == .active,
                    webhookURLString: ShortcutEndpoint.read()
                )
            }
    }
}
