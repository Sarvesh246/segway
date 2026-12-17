import Foundation
import Observation
#if canImport(CoreBluetooth)
import CoreBluetooth
#endif

@MainActor
@Observable
final class ScooterBLEConnectionManager {
    #if canImport(CoreBluetooth)
    let link: CoreBluetoothGATTLink
    let actor: ScooterBLEActor
    var discovered: [DiscoveredScooter] = []
    var bluetoothState = "Initializing"
    #endif
    var isScanning = false
    var isConnecting = false
    private var monitorTask: Task<Void, Never>?

    init() {
        #if canImport(CoreBluetooth)
        let gattLink = CoreBluetoothGATTLink()
        self.link = gattLink
        self.actor = ScooterBLEActor(link: gattLink, registers: .unverifiedEmpty)
        gattLink.onScanUpdate = { [weak self] list in
            self?.discovered = list
        }
        gattLink.onStateChange = { [weak self] state in
            self?.bluetoothState = Self.label(for: state)
            if state != .poweredOn { self?.isScanning = false }
        }
        #endif
    }

    func startScan() {
        #if canImport(CoreBluetooth)
        guard link.state == .poweredOn else {
            bluetoothState = Self.label(for: link.state)
            return
        }
        isScanning = true
        link.startScan()
        #endif
    }

    func stopScan() {
        #if canImport(CoreBluetooth)
        isScanning = false
        link.stopScan()
        #endif
    }

    func connect(to deviceID: UUID? = nil, appState: AppState) async {
        #if canImport(CoreBluetooth)
        guard !isConnecting, !appState.isBLEConnected, !appState.ride.data.moving else { return }
        appState.attachBLEActor(actor)
        appState.setBLEError(nil)
        link.onRSSI = { [weak appState] rssi in
            appState?.ride.proximity.ingestRSSI(rssi)
        }

        let credentials = KeychainCredentialStore.shared
        guard let pairing = try? credentials.loadBLEPairing() else {
            appState.setBLEError("Missing BLE pairing credentials (ident & pwd). Import your QR payload first.")
            if appState.activeDrawer == nil { appState.isCredentialImportPresented = true }
            return
        }

        isConnecting = true
        defer { isConnecting = false }

        let savedName = try? credentials.string(for: .bleName)
        var targetID = deviceID ?? (try? credentials.peripheralUUID())
        if targetID == nil {
            startScan()
            for _ in 0..<20 {
                if let match = preferredScooter(named: savedName) {
                    targetID = match.id
                    break
                }
                do { try await Task.sleep(for: .milliseconds(200)) } catch { stopScan(); return }
            }
            stopScan()
        }

        guard let targetID else {
            appState.setBLEError("No Segway scooter found. Close the original Segway app and power on your scooter.")
            return
        }

        let name = discovered.first { $0.id == targetID }?.name ?? link.knownName(for: targetID)
        let resolved = Pairing(name: name.map { Data($0.utf8) } ?? pairing.name,
                               serial: pairing.serial, password: pairing.password)

        do {
            try await actor.connect(device: targetID, pairing: resolved)
            try? credentials.setPeripheralUUID(targetID)
            if let name { try? credentials.setString(name, for: .bleName) }
            appState.markBLEConnected()
            startSessionMonitor(appState: appState)
        } catch {
            appState.handleBLEDisconnected(reason: describe(error))
        }
        #else
        appState.setBLEError("CoreBluetooth is unavailable on this platform.")
        #endif
    }

    #if canImport(CoreBluetooth)
    private func preferredScooter(named savedName: String?) -> DiscoveredScooter? {
        discovered.first {
            if let savedName { return $0.name == savedName }
            let lower = $0.name.lowercased()
            return lower.contains("segway") || lower.contains("ninebot") || lower.hasPrefix("e3") || lower.hasPrefix("nb") || lower.hasPrefix("s1d")
        }
    }

    private func startSessionMonitor(appState: AppState) {
        monitorTask?.cancel()
        monitorTask = Task { [weak self, weak appState] in
            while !Task.isCancelled {
                guard let self, let appState else { return }
                let session = await actor.session
                let tx = await actor.handshake.lastTX
                let rx = await actor.handshake.lastRX
                guard !Task.isCancelled else { return }
                if session == nil {
                    if appState.isBLEConnected {
                        appState.handleBLEDisconnected(reason: "Scooter BLE session closed.")
                    }
                    return
                }
                appState.updateBLECounters(tx: tx, rx: rx)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func describe(_ error: any Error) -> String {
        switch error {
        case BLEError.released: "Paused for original Segway app (5 min release)."
        case BLEError.timeout: "BLE handshake timed out. Ensure original Segway app is closed."
        case BLEError.unavailable: "Bluetooth is off or unauthorized."
        case BLEError.disconnected: "Scooter disconnected during handshake."
        case HandshakeError.authenticationDenied: "Authentication denied — verify your ident/pwd."
        default: "BLE connection failed: \(error.localizedDescription)"
        }
    }

    private static func label(for state: CBManagerState) -> String {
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
