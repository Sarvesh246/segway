import Foundation
#if canImport(Security)
import Security
#endif

enum CredentialStoreError: Error, Equatable, Sendable {
    case invalidQRPayload
    case invalidIdentifier
    case invalidPasswordFormat
    case keychainFailure(Int32)
}

enum CredentialKey: String, CaseIterable, Sendable {
    case bleName = "ble.name"
    case bleIdent = "ble.ident"
    case blePwd = "ble.pwd"
    /// Force Re-Pair password staged before the scooter is told about it, so a crash can't orphan the scooter.
    case blePwdPending = "ble.pwdPending"
    /// The whole pairing in one item, so a partial write can't mix two scooters.
    case blePairing = "ble.pairing"
    case peripheralUUID = "ble.peripheralUUID"
    case googleMapsAPIKey = "api.googleMaps"
    case geminiAPIKey = "api.geminiAIStudio"
    case datebookToken = "auth.datebookToken"
}

struct ParsedBLECredentials: Equatable, Sendable {
    let ident: String
    let pwd: Data
    let peripheralUUID: UUID?
    let name: String?

    var pwdHex: String {
        pwd.map { String(format: "%02x", $0) }.joined()
    }
}

protocol KeychainBackend: Sendable {
    func read(service: String, account: String) throws -> Data?
    func write(_ data: Data, service: String, account: String) throws
    func delete(service: String, account: String) throws
}

#if canImport(Security)
struct SystemKeychainBackend: KeychainBackend {
    func read(service: String, account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw CredentialStoreError.keychainFailure(status) }
        return result as? Data
    }

    func write(_ data: Data, service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var newItem = query
            newItem[kSecValueData as String] = data
            newItem[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(newItem as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw CredentialStoreError.keychainFailure(addStatus) }
        } else if status != errSecSuccess {
            throw CredentialStoreError.keychainFailure(status)
        }
    }

    func delete(service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CredentialStoreError.keychainFailure(status)
        }
    }
}
#endif

final class KeychainCredentialStore: Sendable {
    static let shared = KeychainCredentialStore()

    private let service: String
    private let backend: any KeychainBackend

    #if canImport(Security)
    init(service: String = "com.e3cockpit.credentials", backend: any KeychainBackend = SystemKeychainBackend()) {
        self.service = service
        self.backend = backend
    }
    #else
    init(service: String = "com.e3cockpit.credentials", backend: any KeychainBackend) {
        self.service = service
        self.backend = backend
    }
    #endif

    func setString(_ value: String, for key: CredentialKey) throws {
        guard let data = value.data(using: .utf8) else { return }
        try backend.write(data, service: service, account: key.rawValue)
    }

    func string(for key: CredentialKey) throws -> String? {
        guard let data = try backend.read(service: service, account: key.rawValue) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func setData(_ data: Data, for key: CredentialKey) throws {
        try backend.write(data, service: service, account: key.rawValue)
    }

    func data(for key: CredentialKey) throws -> Data? {
        try backend.read(service: service, account: key.rawValue)
    }

    func setPeripheralUUID(_ uuid: UUID) throws {
        try setString(uuid.uuidString, for: .peripheralUUID)
    }

    func peripheralUUID() throws -> UUID? {
        guard let raw = try string(for: .peripheralUUID) else { return nil }
        return UUID(uuidString: raw)
    }

    func delete(_ key: CredentialKey) throws {
        try backend.delete(service: service, account: key.rawValue)
    }

    private struct StoredPairing: Codable {
        var ident: String
        var pwd: Data
        var name: String?
    }

    private func storedPairing() throws -> StoredPairing? {
        try data(for: .blePairing).flatMap { try? JSONDecoder().decode(StoredPairing.self, from: $0) }
    }

    /// Replaces only the password of the saved pairing.
    func updatePassword(_ password: Data) throws {
        if var stored = try storedPairing() {
            stored.pwd = password
            try setData(try JSONEncoder().encode(stored), for: .blePairing)
        }
        try setData(password, for: .blePwd)
    }

    func saveBLECredentials(_ creds: ParsedBLECredentials) throws {
        let stored = StoredPairing(ident: creds.ident, pwd: creds.pwd,
                                   name: creds.name.flatMap { $0.isEmpty ? nil : $0 })
        try setData(try JSONEncoder().encode(stored), for: .blePairing)
        try delete(.blePwdPending)
        try setString(creds.ident, for: .bleIdent)
        try setData(creds.pwd, for: .blePwd)
        if let uuid = creds.peripheralUUID { try setPeripheralUUID(uuid) }
        else { try delete(.peripheralUUID) }
        if let name = creds.name, !name.isEmpty { try setString(name, for: .bleName) }
        else { try delete(.bleName) }
    }

    func loadBLEPairing() throws -> Pairing? {
        let stored = try storedPairing()
        guard let ident = try stored?.ident ?? string(for: .bleIdent),
              let identData = ident.data(using: .ascii), identData.count == 14,
              let pwd = try stored?.pwd ?? data(for: .blePwd), pwd.count == 16 else {
            return nil
        }
        // The advertised name can be learned after import.
        let name = try string(for: .bleName) ?? stored?.name ?? ident
        return Pairing(name: Data(name.utf8), serial: identData, password: pwd)
    }

    /// Parses QR payloads matching `segway-ninebot-ble` (JSON, URL query, or delimited `ident:pwd`).
    static func parseQRPayload(_ raw: String) throws -> ParsedBLECredentials {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CredentialStoreError.invalidQRPayload }

        if trimmed.hasPrefix("{"), let jsonData = trimmed.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] {
            return try buildCredentials(
                ident: (dict["serial"] ?? dict["ident"] ?? dict["id"]) as? String,
                pwdRaw: (dict["pwd"] ?? dict["password"] ?? dict["key"]) as? String,
                uuidRaw: (dict["peripheralUUID"] ?? dict["uuid"]) as? String,
                name: dict["name"] as? String
            )
        }

        if let comps = URLComponents(string: trimmed.contains("://") ? trimmed : "https://local.invalid?\(trimmed)"),
           let items = comps.queryItems, !items.isEmpty {
            let map = Dictionary(items.compactMap { item in item.value.map { (item.name.lowercased(), $0) } },
                                 uniquingKeysWith: { first, _ in first })
            if map["ident"] != nil || map["serial"] != nil || map["id"] != nil {
                return try buildCredentials(
                    ident: map["serial"] ?? map["ident"] ?? map["id"],
                    pwdRaw: map["pwd"] ?? map["password"] ?? map["key"],
                    uuidRaw: map["uuid"] ?? map["peripheraluuid"],
                    name: map["name"]
                )
            }
        }

        // Split at the first separator only: passwords may themselves be colon-separated hex.
        if let index = trimmed.firstIndex(where: { ":|;,".contains($0) }) {
            let separator = trimmed[index]
            var password = String(trimmed[trimmed.index(after: index)...])
            var uuidRaw: String?
            if let last = password.lastIndex(of: separator) {
                let tail = String(password[password.index(after: last)...])
                // A trailing group of 36 characters is an identifier, not a password byte.
                if tail.count == 36 {
                    uuidRaw = tail
                    password = String(password[..<last])
                }
            }
            return try buildCredentials(ident: String(trimmed[..<index]), pwdRaw: password,
                                        uuidRaw: uuidRaw, name: nil)
        }

        throw CredentialStoreError.invalidQRPayload
    }

    private static func buildCredentials(
        ident: String?, pwdRaw: String?, uuidRaw: String?, name: String?
    ) throws -> ParsedBLECredentials {
        let cleanIdent = ident?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let identData = cleanIdent.data(using: .ascii), identData.count == 14 else {
            throw CredentialStoreError.invalidIdentifier
        }
        guard let pwdRaw else { throw CredentialStoreError.invalidPasswordFormat }
        let pwd = try decodePassword(pwdRaw)
        var uuid: UUID?
        if let raw = uuidRaw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            guard let parsed = UUID(uuidString: raw) else { throw CredentialStoreError.invalidIdentifier }
            uuid = parsed
        }
        return ParsedBLECredentials(ident: cleanIdent, pwd: pwd, peripheralUUID: uuid, name: name)
    }

    private static func decodePassword(_ raw: String) throws -> Data {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let unprefixed = trimmed.lowercased().hasPrefix("0x") ? String(trimmed.dropFirst(2)) : trimmed
        let hexCandidate = unprefixed
            .replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: " ", with: "")
        if hexCandidate.count == 32, let hexData = Data(hexString: hexCandidate), hexData.count == 16 {
            return hexData
        }
        if let b64 = Data(base64Encoded: trimmed), b64.count == 16 {
            return b64
        }
        // Sixteen characters that look like cut-off hex are a typo, not a text password.
        let looksLikeHex = hexCandidate.allSatisfy { $0.isHexDigit }
        if !looksLikeHex, let utf8 = trimmed.data(using: .utf8), utf8.count == 16 {
            return utf8
        }
        throw CredentialStoreError.invalidPasswordFormat
    }
}

private extension Data {
    init?(hexString: String) {
        let chars = Array(hexString)
        guard chars.count % 2 == 0 else { return nil }
        var bytes = Data()
        bytes.reserveCapacity(chars.count / 2)
        for idx in stride(from: 0, to: chars.count, by: 2) {
            guard let byte = UInt8(String(chars[idx...idx + 1]), radix: 16) else { return nil }
            bytes.append(byte)
        }
        self = bytes
    }
}
