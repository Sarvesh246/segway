import Foundation
import Observation
import os

enum MapProvider: String, CaseIterable, Sendable {
    case apple
    case google

    var label: String {
        switch self {
        case .apple: "Apple Maps"
        case .google: "Google Maps"
        }
    }
}

enum MapsConfiguration {
    private static let lock = OSAllocatedUnfairLock<String?>(initialState: nil)
    private static let defaultsKey = "google.maps.apiKey"
    static let providerKey = "maps.provider"
    static let removedKey = "google.maps.removed"

    /// Web requests use current credentials even when the SDK has already locked its key.
    static var key: String? {
        resolveCurrentStoredKey()
    }

    static var currentProvider: MapProvider {
        if let raw = UserDefaults.standard.string(forKey: providerKey),
           let provider = MapProvider(rawValue: raw) {
            return provider
        }
        return UserDefaults.standard.bool(forKey: "maps.google") ? .google : .apple
    }

    static func setProvider(_ provider: MapProvider) {
        UserDefaults.standard.set(provider.rawValue, forKey: providerKey)
        UserDefaults.standard.set(provider == .google, forKey: "maps.google")
    }

    static func resolveCurrentStoredKey() -> String? {
        resolve(
            stored: try? KeychainCredentialStore.shared.string(for: .googleMapsAPIKey),
            userDefaults: UserDefaults.standard.string(forKey: defaultsKey),
            bundled: bundledKey
        )
    }

    /// The build-time key is ignored once the rider has removed the key in Settings.
    static var bundledKey: String? {
        guard !UserDefaults.standard.bool(forKey: removedKey) else { return nil }
        return Bundle.main.object(forInfoDictionaryKey: "GoogleMapsAPIKey") as? String
    }

    fileprivate static func lockActiveKey(_ value: String) {
        lock.withLock { current in
            if current == nil { current = value }
        }
    }

    fileprivate static var activeKey: String? {
        lock.withLock { $0 }
    }

    static func resolve(stored: String?, userDefaults: String? = nil, bundled: String?) -> String? {
        for candidate in [stored, userDefaults, bundled] {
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
    private(set) var keyVersion = 0
    var tileStatus: TileRenderStatus = .idle
    var temporaryAppleFallback = false
    var placesDiagnostic: String = "Untested"
    var routesDiagnostic: String = "Untested"
    var isTestingDiagnostics = false

    enum TileRenderStatus: String, Sendable {
        case idle = "Not loaded yet"
        case loading = "Loading tiles…"
        case rendered = "Tiles loaded"
        case timedOut = "Couldn’t load"
    }

    static var installedBundleID: String {
        Bundle.main.bundleIdentifier ?? "unknown"
    }

    static var bundleIDMatchesCanonical: Bool {
        installedBundleID == "com.e3cockpit.app"
    }

    var usesGoogle: Bool {
        provider == .google && hasSavedKey && isSDKActive && !needsRestartForNewKey && !temporaryAppleFallback
    }

    var provider: MapProvider {
        didSet {
            if usesProcessLock { MapsConfiguration.setProvider(provider) }
        }
    }

    init(store: KeychainCredentialStore = .shared, isShared: Bool = true) {
        self.store = store
        self.usesProcessLock = isShared
        self.provider = isShared ? MapsConfiguration.currentProvider : .apple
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
            userDefaults: usesProcessLock ? UserDefaults.standard.string(forKey: "google.maps.apiKey") : nil,
            bundled: usesProcessLock ? MapsConfiguration.bundledKey : nil
        )
        hasSavedKey = resolved != nil
        isSDKActive = activeProcessKey != nil
        if usesProcessLock {
            let storedProvider = MapsConfiguration.currentProvider
            if provider != storedProvider { provider = storedProvider }
        }
    }

    @discardableResult
    func ensureSDKActivated(_ provideKey: (String) -> Bool) -> Bool {
        if isSDKActive { return true }
        guard let candidate = MapsConfiguration.resolve(
            stored: try? store.string(for: .googleMapsAPIKey),
            userDefaults: usesProcessLock ? UserDefaults.standard.string(forKey: "google.maps.apiKey") : nil,
            bundled: usesProcessLock ? MapsConfiguration.bundledKey : nil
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
        keyVersion += 1
        return true
    }

    func save(_ raw: String, provideKey: (String) -> Bool) -> Bool {
        guard let value = MapsConfiguration.resolve(stored: raw, bundled: nil) else { return false }
        do {
            try store.setString(value, for: .googleMapsAPIKey)
            if usesProcessLock { UserDefaults.standard.set(false, forKey: MapsConfiguration.removedKey) }
            hasSavedKey = true
            if let loaded = activeProcessKey {
                needsRestartForNewKey = (loaded != value)
            } else if provideKey(value) {
                if usesProcessLock { MapsConfiguration.lockActiveKey(value) }
                else { localActiveKey = value }
                isSDKActive = true
                needsRestartForNewKey = false
                keyVersion += 1
            }
            return true
        } catch {
            return false
        }
    }

    func remove() {
        try? store.delete(.googleMapsAPIKey)
        if usesProcessLock {
            UserDefaults.standard.removeObject(forKey: "google.maps.apiKey")
            UserDefaults.standard.set(true, forKey: MapsConfiguration.removedKey)
        }
        refresh()
        needsRestartForNewKey = isSDKActive
        temporaryAppleFallback = false
        tileStatus = .idle
    }
}
