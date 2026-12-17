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
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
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
        Section("Apple Shortcuts") {
            SecureField("HTTPS webhook URL", text: $endpoint)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .privacySensitive().disabled(enabled)
            Button("Save webhook") {
                failed = !ShortcutEndpoint.save(endpoint)
                if !failed {
                    saved = endpoint
                    enabled = false
                }
            }.disabled(!ShortcutEndpoint.valid(endpoint) || saved == endpoint || enabled)
            if failed { Text("Couldn’t save to Keychain.").foregroundStyle(DesignSystem.Palette.critical) }
            Toggle("80% Smart Charge Guard", isOn: $enabled)
                .disabled(!enabled && (saved.isEmpty || saved != endpoint))
            Text("With the app active and speed confirmed at zero, charging at or above 80% triggers an empty POST. Relaunching may repeat it. Set the shortcut to turn the plug off.")
                .drawerNote()
            if let status = ride.webhookStatus {
                Text(status).drawerNote()
            }
            Toggle("Always-On Charging Screen", isOn: $awake)
            Text("Keeps this app awake while a connected scooter reports charging.").drawerNote()
        }
        .drawerRows()
        .onAppear {
            saved = ShortcutEndpoint.read() ?? ""
            endpoint = saved
        }
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct ChargingMonitor: ViewModifier {
    let ride: CockpitRide
    @Environment(\.scenePhase) private var phase
    @AppStorage("charge.guard") private var enabled = false
    @State private var sent = false

    private var ready: Bool {
        enabled && phase == .active && ride.data.stopped && ride.data.activeCharge != nil
            && (ride.data.telemetry.stateOfChargePercent.live ?? -1) >= 80
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: ride.data.connected ? ride.data.charging?.pluggedIn.live : nil) { _, plugged in
                if plugged == false { sent = false }
            }
            .onChange(of: ready, initial: true) { _, ready in
                guard ready, !sent else { return }
                guard let string = ShortcutEndpoint.read(), ShortcutEndpoint.valid(string),
                      let url = URL(string: string) else {
                    ride.webhookStatus = "Webhook unavailable. Check the saved URL."
                    return
                }
                sent = true
                ride.webhookStatus = "Sending charge request…"
                var request = URLRequest(url: url, timeoutInterval: 10)
                request.httpMethod = "POST"
                let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
                session.dataTask(with: request) { [ride] _, response, error in
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                    let success = error == nil && (200..<300).contains(code)
                    Task { @MainActor in
                        ride.webhookStatus = success
                            ? "Last webhook accepted. Check the plug to confirm charging stopped."
                            : "Last webhook failed. Check the plug manually."
                    }
                }.resume()
                session.finishTasksAndInvalidate()
            }
    }
}
