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
    private(set) var discovered: [DiscoveredScooter] = []
    var choices: [DiscoveredScooter] = []
    var showingChoices = false
    var bluetoothState = "Initializing"
    #endif
    var isScanning = false
    var isConnecting = false
    private var monitorTask: Task<Void, Never>?

    init() {
        #if canImport(CoreBluetooth)
        let gattLink = CoreBluetoothGATTLink()
        self.link = gattLink
        self.actor = ScooterBLEActor(link: gattLink, registers: (try? RegisterMap.bundled()) ?? .unverifiedEmpty)
        gattLink.discovery.onUpdate = { [weak self] list in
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
        if link.state == .poweredOn { link.stopScan() }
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
            appState.setBLEError("Import your pairing link or QR code to connect.")
            if appState.activeDrawer == nil { appState.isCredentialImportPresented = true }
            return
        }

        isConnecting = true
        defer { isConnecting = false }

        showingChoices = false
        choices = []
        guard await ready(appState) else { return }
        let savedName = try? credentials.string(for: .bleName)
        let savedID = try? credentials.peripheralUUID()
        let serial = String(decoding: pairing.serial, as: UTF8.self)
        let target: DiscoveredScooter
        if let deviceID {
            target = discovered.first { $0.id == deviceID } ?? DiscoveredScooter(id: deviceID)
        } else {
            guard let match = await findScooter(serial: serial, savedName: savedName, savedID: savedID,
                                               appState: appState) else { return }
            target = match
        }
        guard !Task.isCancelled, !appState.ride.data.moving,
              (try? credentials.loadBLEPairing()) == pairing else { return }
        let targetID = target.id
        let resolved = Pairing(name: target.handshakeName(fallback: pairing.name),
                               serial: pairing.serial, password: pairing.password)
        do {
            try await actor.connect(device: targetID, pairing: resolved)
            try? credentials.setPeripheralUUID(targetID)
            if let name = target.name { try? credentials.setString(name, for: .bleName) }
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
    private func ready(_ appState: AppState) async -> Bool {
        for _ in 0..<50 {
            if link.state != .unknown && link.state != .resetting { break }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        }
        guard link.state == .poweredOn else {
            appState.setBLEError(Self.unavailableMessage(link.state))
            return false
        }
        return true
    }

    private static func unavailableMessage(_ state: CBManagerState) -> String {
        switch state {
        case .unauthorized: "Allow Segway + in Settings → Privacy & Security → Bluetooth."
        case .poweredOff: "Turn on Bluetooth in Settings and try again."
        case .unsupported: "This device does not support Bluetooth LE."
        default: "Bluetooth is starting up. Try connecting again in a moment."
        }
    }

    private func findScooter(serial: String, savedName: String?, savedID: UUID?,
                             appState: AppState) async -> DiscoveredScooter? {
        startScan()
        defer { stopScan() }
        for _ in 0..<60 {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return nil }
            guard !appState.ride.data.moving else { return nil }
            guard link.state == .poweredOn, isScanning else {
                appState.setBLEError(Self.unavailableMessage(link.state))
                return nil
            }
            if let match = DiscoveredScooter.preferred(in: discovered, serial: serial, savedName: savedName,
                                                       savedID: savedID) {
                return match
            }
        }
        choices = discovered.filter { $0.resemblesScooter || $0.matches(serial) || $0.matches(savedName) }
        if !choices.isEmpty || (savedID == nil && discovered.contains(where: { $0.name != nil })) {
            showingChoices = true
            appState.setBLEError("No exact serial match. Choose your scooter or retry with the scooter awake.")
        } else if let savedID {
            // A previously authenticated device can reconnect without advertising.
            return DiscoveredScooter(id: savedID)
        } else {
            let status = discovered.isEmpty ? "No Bluetooth devices detected." : "Bluetooth is working, but no matching scooter appeared."
            appState.setBLEError(status + " Wake your scooter, close Segway Mobility on nearby phones and retry within a few feet.")
        }
        return nil
    }

    private func startSessionMonitor(appState: AppState) {
        monitorTask?.cancel()
        monitorTask = Task { [weak self, weak appState] in
            while !Task.isCancelled {
                guard let self, let appState else { return }
                let (session, tx, rx, sample, rtt) = await actor.snapshot()
                guard !Task.isCancelled else { return }
                if session == nil {
                    if appState.isBLEConnected {
                        appState.handleBLEDisconnected(reason: "Scooter BLE session closed.")
                    }
                    return
                }
                guard appState.isBLEConnected else { return }
                if sample != appState.ride.data.telemetry {
                    appState.applyLiveTelemetry(sample, tx: tx, rx: rx, rttMs: rtt)
                } else if tx != appState.txCounter.live || rx != appState.rxCounter.live {
                    appState.updateBLECounters(tx: tx, rx: rx)
                }
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            }
        }
    }

    private func describe(_ error: any Error) -> String {
        switch error {
        case BLEError.released: "Paused for original Segway app (5 min release)."
        case BLEError.timeout: "BLE handshake timed out. Ensure original Segway app is closed."
        case BLEError.unavailable: "Bluetooth or the scooter service is unavailable. Check Bluetooth access and the selected scooter."
        case HandshakeError.identityMismatch: "The scooter’s serial does not match the imported link. Check which scooter you selected."
        case HandshakeError.missingPairing: "The scooter did not report an existing pairing. Check it in Segway Mobility."
        case BLEError.disconnected: "Scooter disconnected during handshake."
        case HandshakeError.authenticationDenied: "Scooter found, but authentication failed. Import the latest pairing link."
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
