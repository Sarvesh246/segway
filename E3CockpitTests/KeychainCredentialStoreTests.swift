import Foundation
import Synchronization
import XCTest
@testable import E3Cockpit

private final class InMemoryKeychainBackend: KeychainBackend {
    private let storage = Mutex<[String: Data]>([:])

    func read(service: String, account: String) throws -> Data? {
        storage.withLock { $0["\(service)::\(account)"] }
    }

    func write(_ data: Data, service: String, account: String) throws {
        storage.withLock { $0["\(service)::\(account)"] = data }
    }

    func delete(service: String, account: String) throws {
        _ = storage.withLock { $0.removeValue(forKey: "\(service)::\(account)") }
    }
}

final class KeychainCredentialStoreTests: XCTestCase {
    func testMapsKeyPrefersKeychainAndIgnoresUnexpandedBuildSettings() throws {
        let store = KeychainCredentialStore(service: "test.e3", backend: InMemoryKeychainBackend())

        XCTAssertNil(store.googleMapsKey(bundledKey: "  $(GOOGLE_MAPS_API_KEY)  "))
        XCTAssertEqual(store.googleMapsKey(bundledKey: "  bundled-key  "), "bundled-key")
        try store.setString("  stored-key  ", for: .googleMapsAPIKey)
        XCTAssertEqual(store.googleMapsKey(bundledKey: "bundled-key"), "stored-key")
        try store.setString(" ", for: .googleMapsAPIKey)
        XCTAssertEqual(store.googleMapsKey(bundledKey: "bundled-key"), "bundled-key")
    }

    func testParseQRPayloadFormats() throws {
        let hexPwd = "00112233445566778899aabbccddeeff"
        let ident = "N4GSD2410A1234"
        let uuid = "12345678-1234-1234-1234-1234567890AB"

        let jsonParsed = try KeychainCredentialStore.parseQRPayload(
            #"{"ident":"\#(ident)","pwd":"\#(hexPwd)","uuid":"\#(uuid)"}"#
        )
        XCTAssertEqual(jsonParsed.ident, ident)
        XCTAssertEqual(jsonParsed.pwdHex, hexPwd)
        XCTAssertEqual(jsonParsed.peripheralUUID?.uuidString, uuid)

        let urlParsed = try KeychainCredentialStore.parseQRPayload(
            "ninebot://pair?ident=\(ident)&pwd=\(hexPwd)"
        )
        XCTAssertEqual(urlParsed.ident, ident)
        XCTAssertEqual(urlParsed.pwdHex, hexPwd)

        let delimited = try KeychainCredentialStore.parseQRPayload("\(ident):\(hexPwd)")
        XCTAssertEqual(delimited.ident, ident)
        XCTAssertEqual(delimited.pwdHex, hexPwd)
    }

    func testStoreRoundTripAndLoadPairing() throws {
        let store = KeychainCredentialStore(service: "test.e3", backend: InMemoryKeychainBackend())
        let parsed = try KeychainCredentialStore.parseQRPayload("N4GSD2410A1234:00112233445566778899aabbccddeeff")
        try store.saveBLECredentials(parsed)
        try store.setString("maps-key", for: .googleMapsAPIKey)
        try store.setString("gemini-key", for: .geminiAPIKey)
        try store.setString("datebook-tok", for: .datebookToken)

        let pairing = try XCTUnwrap(store.loadBLEPairing())
        XCTAssertEqual(String(data: pairing.serial, encoding: .ascii), "N4GSD2410A1234")
        XCTAssertEqual(pairing.password, parsed.pwd)
        XCTAssertEqual(try store.string(for: .googleMapsAPIKey), "maps-key")
        XCTAssertEqual(try store.string(for: .geminiAPIKey), "gemini-key")
        XCTAssertEqual(try store.string(for: .datebookToken), "datebook-tok")
    }
}
