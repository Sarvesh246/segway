import Foundation
import Observation
import os

enum MapsConfiguration {
    private static let lock = OSAllocatedUnfairLock<String?>(initialState: nil)

    /// Returns the active process key once the Maps SDK is initialized, or resolves from Keychain / Info.plist.
    static var key: String? {
        if let active = lock.withLock({ $0 }) { return active }
        return resolveCurrentStoredKey()
    }

    static func resolveCurrentStoredKey() -> String? {
        resolve(
            stored: try? KeychainCredentialStore.shared.string(for: .googleMapsAPIKey),
            bundled: Bundle.main.object(forInfoDictionaryKey: "GoogleMapsAPIKey") as? String
        )
    }

    fileprivate static func lockActiveKey(_ value: String) {
        lock.withLock { current in
            if current == nil { current = value }
        }
    }

    fileprivate static var activeKey: String? {
        lock.withLock { $0 }
    }

    static func resolve(stored: String?, bundled: String?) -> String? {
        for candidate in [stored, bundled] {
            if let key = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
               !key.isEmpty, !key.hasPrefix("$(") { return key }
        }
        return nil
    }
}

@MainActor
@Observable
final class MapsState {
    static let shared = MapsState()

    private let store: KeychainCredentialStore
    private(set) var hasSavedKey = false
    private(set) var isSDKActive = false
    private(set) var needsRestartForNewKey = false

    init(store: KeychainCredentialStore = .shared, isShared: Bool = true) {
        self.store = store
        self.usesProcessLock = isShared
        refresh()
    }

    private let usesProcessLock: Bool
    private var localActiveKey: String?

    private var activeProcessKey: String? {
        usesProcessLock ? MapsConfiguration.activeKey : localActiveKey
    }

    func refresh() {
        let resolved = MapsConfiguration.resolve(
            stored: try? store.string(for: .googleMapsAPIKey),
            bundled: usesProcessLock ? Bundle.main.object(forInfoDictionaryKey: "GoogleMapsAPIKey") as? String : nil
        )
        hasSavedKey = resolved != nil
        isSDKActive = activeProcessKey != nil
    }

    @discardableResult
    func ensureSDKActivated(_ provideKey: (String) -> Bool) -> Bool {
        if isSDKActive { return true }
        guard let candidate = MapsConfiguration.resolve(
            stored: try? store.string(for: .googleMapsAPIKey),
            bundled: usesProcessLock ? Bundle.main.object(forInfoDictionaryKey: "GoogleMapsAPIKey") as? String : nil
        ) else {
            hasSavedKey = false
            return false
        }
        hasSavedKey = true
        guard provideKey(candidate) else { return false }
        if usesProcessLock { MapsConfiguration.lockActiveKey(candidate) }
        else { localActiveKey = candidate }
        isSDKActive = true
        needsRestartForNewKey = false
        return true
    }

    func save(_ raw: String, provideKey: (String) -> Bool) -> Bool {
        guard let value = MapsConfiguration.resolve(stored: raw, bundled: nil) else { return false }
        do {
            try store.setString(value, for: .googleMapsAPIKey)
            hasSavedKey = true
            if let loaded = activeProcessKey {
                needsRestartForNewKey = (loaded != value)
            } else if provideKey(value) {
                if usesProcessLock { MapsConfiguration.lockActiveKey(value) }
                else { localActiveKey = value }
                isSDKActive = true
                needsRestartForNewKey = false
            }
            return true
        } catch {
            return false
        }
    }

    func remove() {
        try? store.delete(for: .googleMapsAPIKey)
        refresh()
        needsRestartForNewKey = isSDKActive
    }
}
