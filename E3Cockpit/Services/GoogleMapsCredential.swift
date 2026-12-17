import Foundation

extension KeychainCredentialStore {
    func googleMapsKey(
        bundledKey: String? = Bundle.main.object(forInfoDictionaryKey: "GoogleMapsAPIKey") as? String
    ) -> String? {
        for candidate in [try? string(for: .googleMapsAPIKey), bundledKey] {
            if let key = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
               !key.isEmpty, !key.hasPrefix("$(") {
                return key
            }
        }
        return nil
    }
}
