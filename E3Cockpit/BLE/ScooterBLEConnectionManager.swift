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
    var selectedDeviceID: UUID?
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
        guard !isConnecting else { return }
        appState.attachBLEActor(actor)
        appState.lastBLEError = nil
        link.onRSSI = { [weak appState] rssi in
            appState?.ride.proximity.updateRSSI(rssi)
        }

        let credentials = KeychainCredentialStore.shared
        guard let pairing = try? credentials.loadBLEPairing() else {
            appState.lastBLEError = "Missing BLE pairing credentials (ident & pwd). Import your QR payload first."
            appState.isCredentialImportPresented = true
            return
        }

        isConnecting = true
        defer { isConnecting = false }

        var targetID = deviceID ?? selectedDeviceID ?? (try? credentials.peripheralUUID())
        if targetID == nil {
            startScan()
            for _ in 0..<20 {
                if let match = preferredScooter() {
                    targetID = match.id
                    break
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
            stopScan()
        }

        guard let targetID else {
            appState.lastBLEError = "No Segway scooter found. Close the original Segway app and power on your scooter."
            return
        }

        selectedDeviceID = targetID
        try? credentials.setPeripheralUUID(targetID)

        do {
            try await actor.connect(device: targetID, pairing: pairing)
            appState.markBLEConnected()
            startSessionMonitor(appState: appState)
        } catch {
            appState.handleBLEDisconnected(reason: describe(error))
        }
        #else
        appState.lastBLEError = "CoreBluetooth is unavailable on this platform."
        #endif
    }

    #if canImport(CoreBluetooth)
    private func preferredScooter() -> DiscoveredScooter? {
        discovered.first {
            let lower = $0.name.lowercased()
            return lower.contains("segway") || lower.contains("ninebot") || lower.contains("e3") || lower.contains("nb")
        } ?? discovered.first
    }

    private func startSessionMonitor(appState: AppState) {
        monitorTask?.cancel()
        monitorTask = Task { [weak self, weak appState] in
            while !Task.isCancelled {
                guard let self, let appState else { return }
                let session = await actor.session
                let tx = await actor.handshake.txCounter
                let rx = await actor.handshake.rxCounter
                appState.updateBLECounters(tx: tx, rx: rx)
                if session == nil {
                    if appState.isBLEConnected {
                        appState.handleBLEDisconnected(reason: "Scooter BLE session closed.")
                    }
                    return
                }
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
