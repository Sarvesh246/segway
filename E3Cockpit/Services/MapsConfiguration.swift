import Foundation

enum MapsConfiguration {
    // The SDK and the route clients must agree for the whole process lifetime.
    static let key = resolve(stored: try? KeychainCredentialStore.shared.string(for: .googleMapsAPIKey),
                             bundled: Bundle.main.object(forInfoDictionaryKey: "GoogleMapsAPIKey") as? String)

    static func resolve(stored: String?, bundled: String?) -> String? {
        for candidate in [stored, bundled] {
            if let key = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
               !key.isEmpty, !key.hasPrefix("$(") { return key }
        }
        return nil
    }
}
