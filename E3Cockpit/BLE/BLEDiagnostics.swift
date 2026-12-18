import Foundation
import Synchronization
#if canImport(CoreBluetooth)
import CoreBluetooth
#endif

enum BLEConnectionPhase: String, Sendable {
    case unavailable = "Bluetooth unavailable"
    case permissionDenied = "Bluetooth permission denied"
    case disconnected = "Disconnected"
    case searching = "Searching"
    case connecting = "Connecting"
    case authenticating = "Authenticating"
    case synchronizing = "Synchronizing"
    case healthy = "Connected"
    case degraded = "Weak signal"
    case reconnecting = "Reconnecting"
    case outOfRange = "Out of range"
    case released = "Paused for Segway app"
    case authFailed = "Pairing failed"
}

struct BLEDiagnosticEvent: Sendable, Codable {
    let timestamp: Date
    let category: String
    let message: String
}

struct BLEDiagnosticSnapshot: Sendable {
    var phase: BLEConnectionPhase = .disconnected
    var disconnectOrigin: String = "None"
    var lastError: String = "None"
    var rssiDBm: Int?
    var rttMs: Double?
    var consecutiveTimeouts: Int = 0
    var queueDepth: Int = 0
    var reconnectCount: Int = 0
    var lastSyncAt: Date?
    var lastPowerState: String = "Unknown"
    var lastModeRead: String = "Unknown"
    var lastCommandCategory: String = "None"
    var lastCommandOutcome: String = "None"
    var events: [BLEDiagnosticEvent] = []
}

final class BLEDiagnosticStore: Sendable {
    static let shared = BLEDiagnosticStore()
    private static let maxEvents = 80
    private let state = Mutex(BLEDiagnosticSnapshot())

    func update(_ body: (inout BLEDiagnosticSnapshot) -> Void) {
        state.withLock { snap in
            body(&snap)
        }
    }

    func record(category: String, message: String, at date: Date = .now) {
        state.withLock { snap in
            snap.events.append(BLEDiagnosticEvent(timestamp: date, category: category, message: message))
            if snap.events.count > Self.maxEvents {
                snap.events.removeFirst(snap.events.count - Self.maxEvents)
            }
        }
    }

    func snapshot() -> BLEDiagnosticSnapshot {
        state.withLock { $0 }
    }

    func clear() {
        state.withLock { snap in
            snap.events.removeAll()
            snap.lastError = "None"
            snap.disconnectOrigin = "None"
            snap.consecutiveTimeouts = 0
            snap.reconnectCount = 0
        }
    }

    func exportText(appVersion: String, build: String, mapSummary: String, gpsSummary: String, speechSummary: String) -> String {
        let snap = snapshot()
        var lines: [String] = [
            "Segway + Diagnostics (Redacted)",
            "App: \(appVersion) (\(build))",
            "Bundle: \(Bundle.main.bundleIdentifier ?? "unknown")",
            "Exported: \(ISO8601DateFormatter().string(from: .now))",
            "",
            "BLE Phase: \(snap.phase.rawValue)",
            "Disconnect Origin: \(snap.disconnectOrigin)",
            "Last Error: \(snap.lastError)",
            "RSSI: \(snap.rssiDBm.map { "\($0) dBm" } ?? "Unavailable")",
            "RTT: \(snap.rttMs.map { String(format: "%.0f ms", $0) } ?? "Unavailable")",
            "Consecutive Timeouts: \(snap.consecutiveTimeouts)",
            "Queue Depth: \(snap.queueDepth)",
            "Reconnect Attempts: \(snap.reconnectCount)",
            "Last Sync: \(snap.lastSyncAt.map { ISO8601DateFormatter().string(from: $0) } ?? "Never")",
            "Last Power State: \(snap.lastPowerState)",
            "Last Mode Read: \(snap.lastModeRead)",
            "Last Command: \(snap.lastCommandCategory) -> \(snap.lastCommandOutcome)",
            "",
            "Maps: \(mapSummary)",
            "GPS: \(gpsSummary)",
            "Speech: \(speechSummary)",
            "",
            "Recent Events (\(snap.events.count)):"
        ]
        let fmt = ISO8601DateFormatter()
        for event in snap.events.suffix(40) {
            lines.append("[\(fmt.string(from: event.timestamp))] [\(event.category)] \(event.message)")
        }
        return lines.joined(separator: "\n")
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case BLEError.released: "Paused for original Segway app (5 min release)."
        case BLEError.timeout: "Couldn't reach scooter. Make sure Segway Mobility is closed."
        case BLEError.unavailable: "Bluetooth is unavailable. Check Settings → Bluetooth."
        case HandshakeError.identityMismatch: "This scooter's serial doesn't match your saved pairing."
        case HandshakeError.missingPairing: "No pairing key found on scooter. Pair in Segway Mobility first."
        case BLEError.disconnected: "Scooter disconnected during setup."
        case HandshakeError.authenticationDenied: "Pairing key didn't match. Import a fresh link."
        default: "Connection failed: \(error.localizedDescription)"
        }
    }

    #if canImport(CoreBluetooth)
    static func bluetoothLabel(for state: CBManagerState) -> String {
        switch state {
        case .poweredOn: "Bluetooth On"
        case .poweredOff: "Bluetooth Off"
        case .unauthorized: "Permission Denied"
        case .unsupported: "Unsupported"
        case .resetting: "Resetting"
        default: "Initializing"
        }
    }
    #endif
}
