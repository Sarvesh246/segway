import Foundation
import Observation
import SwiftUI
#if canImport(CoreBluetooth)
import CoreBluetooth
#endif

@MainActor
@Observable
final class ScooterBLEConnectionManager {
    #if canImport(CoreBluetooth)
    private let cbLink: CoreBluetoothGATTLink?
    let bgLink: any BackgroundGATTLink
    let actor: ScooterBLEActor
    private(set) var discovered: [DiscoveredScooter] = []
    var choices: [DiscoveredScooter] = []
    var showingChoices = false
    var bluetoothState = "Initializing"
    #endif
    var isScanning = false
    var isConnecting = false
    var autoConnectEnabled = true
    var connectionPhase: BLEConnectionPhase = .disconnected
    var isInBackground = false
    var isPollingPaused = false
    var monitorTask: Task<Void, Never>?
    var reconnectTask: Task<Void, Never>?
    var activeSerial: Data?
    var activeDeviceID: UUID?
    var pendingRestoredDevice: UUID?
    /// Set while a rider-initiated power off may still drop the link.
    var expectedPowerOffUntil: Date?
    weak var lastAppState: AppState?
    private let loadPairing: @MainActor () -> Pairing?

    init() {
        self.loadPairing = { try? KeychainCredentialStore.shared.loadBLEPairing() }
        #if canImport(CoreBluetooth)
        let gattLink = CoreBluetoothGATTLink()
        self.cbLink = gattLink
        self.bgLink = gattLink
        self.actor = ScooterBLEActor(link: gattLink, registers: (try? RegisterMap.bundled()) ?? .unverifiedEmpty)
        gattLink.discovery.onUpdate = { [weak self] list in
            self?.discovered = list
        }
        gattLink.onStateChange = { [weak self] state in
            self?.bluetoothState = Self.label(for: state)
            if state != .poweredOn {
                self?.isScanning = false
                self?.connectionPhase = state == .unauthorized ? .permissionDenied : .unavailable
            }
        }
        gattLink.onRestoredPeripheral = { [weak self] deviceID, state in
            self?.handleRestoredPeripheral(deviceID: deviceID, state: state)
        }
        gattLink.onUnexpectedDisconnect = { [weak self] deviceID in
            self?.handleUnexpectedDisconnect(deviceID: deviceID)
        }
        gattLink.onBackgroundConnect = { [weak self] deviceID in
            self?.handleBackgroundConnect(deviceID: deviceID)
        }
        #endif
    }

    #if canImport(CoreBluetooth)
    init(
        testLink: any BackgroundGATTLink,
        registers: RegisterMap = .unverifiedEmpty,
        loadPairing: @escaping @MainActor () -> Pairing?
    ) {
        self.cbLink = nil
        self.bgLink = testLink
        self.actor = ScooterBLEActor(link: testLink, registers: registers)
        self.loadPairing = loadPairing
        self.bluetoothState = "On"
    }
    #endif

    func startScan() {
        #if canImport(CoreBluetooth)
        guard let cbLink else { return }
        guard cbLink.state == .poweredOn else {
            bluetoothState = Self.label(for: cbLink.state)
            return
        }
        isScanning = true
        cbLink.startScan()
        #endif
    }

    func stopScan() {
        #if canImport(CoreBluetooth)
        isScanning = false
        if cbLink?.state == .poweredOn { cbLink?.stopScan() }
        #endif
    }

    func connect(to deviceID: UUID? = nil, appState: AppState, silentIfUnpaired: Bool = false, retrying: Bool = false) async {
        #if canImport(CoreBluetooth)
        lastAppState = appState
        // Automatic recovery may reconnect mid-ride; controls stay locked by the speed gate.
        guard !isConnecting, !appState.isBLEConnected, retrying || !appState.ride.data.moving else { return }
        if !retrying { cancelAutoReconnect() }
        appState.attachBLEActor(actor)
        appState.setBLEError(nil)
        cbLink?.onRSSI = { [weak appState, actor] rssi in
            appState?.ride.proximity.ingestRSSI(rssi)
            Task { await actor.ingestSignalQuality(rssi: rssi) }
        }

        let credentials = KeychainCredentialStore.shared
        guard let pairing = loadPairing() else {
            connectionPhase = .disconnected
            if !silentIfUnpaired {
                appState.setBLEError("Import your pairing link or QR code to connect.")
                if appState.activeDrawer == nil { appState.isCredentialImportPresented = true }
            }
            return
        }
        activeSerial = pairing.serial
        appState.restoreCachedStateIfNeeded(for: pairing.serial)
        isConnecting = true
        connectionPhase = retrying ? .reconnecting : .searching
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
        } else if cbLink == nil {
            target = DiscoveredScooter(id: savedID ?? activeDeviceID ?? UUID(), localName: savedName)
        } else {
            guard let match = await findScooter(serial: serial, savedName: savedName, savedID: savedID,
                                               retrying: retrying, appState: appState) else { return }
            target = match
        }
        guard !Task.isCancelled, retrying || !appState.ride.data.moving, loadPairing() == pairing else { return }
        let targetID = target.id
        activeDeviceID = targetID
        let resolved = Pairing(name: target.handshakeName(fallback: pairing.name),
                               serial: pairing.serial, password: pairing.password)
        var lastError: (any Error)?
        for attempt in 0..<3 {
            guard !Task.isCancelled, retrying || !appState.ride.data.moving else { return }
            do {
                connectionPhase = .connecting
                try await actor.connect(device: targetID, pairing: resolved)
                await didConnect(to: target, appState: appState)
                return
            } catch {
                lastError = error
                if !Self.shouldRetryConnect(error) || attempt == 2 { break }
                try? await Task.sleep(for: .milliseconds(attempt == 0 ? 800 : 1500))
            }
        }
        if await recoverStagedPairing(resolved, target: target, appState: appState) { return }
        if isInBackground, autoConnectEnabled, !appState.isReleasePaused {
            bgLink.queuePendingBackgroundConnect(device: targetID)
        }
        if let lastError {
            connectionPhase = .outOfRange
            let desc = BLEDiagnosticStore.describe(lastError)
            BLEDiagnosticStore.shared.update { $0.lastError = desc; $0.phase = .outOfRange }
            appState.handleBLEDisconnected(reason: desc)
        }
        #else
        appState.setBLEError("CoreBluetooth is unavailable on this platform.")
        #endif
    }

    func cancelAutoReconnect() { reconnectTask?.cancel(); reconnectTask = nil }

    private static func shouldRetryConnect(_ error: any Error) -> Bool {
        if let ble = error as? BLEError { return ble == .timeout || ble == .disconnected }
        return (error as? HandshakeError) == .rejected
    }

    #if canImport(CoreBluetooth)
    private func ready(_ appState: AppState) async -> Bool {
        guard let cbLink else { return true }
        for _ in 0..<50 {
            if cbLink.state != .unknown && cbLink.state != .resetting { break }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        }
        guard cbLink.state == .poweredOn else {
            appState.setBLEError(Self.unavailableMessage(cbLink.state))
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

    private func findScooter(serial: String, savedName: String?, savedID: UUID?, retrying: Bool,
                             appState: AppState) async -> DiscoveredScooter? {
        guard let cbLink else { return savedID.map { DiscoveredScooter(id: $0, localName: savedName) } }
        startScan()
        defer { stopScan() }
        let scanSteps = savedID == nil ? 45 : 8
        for _ in 0..<scanSteps {
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return nil }
            guard retrying || !appState.ride.data.moving else { return nil }
            guard cbLink.state == .poweredOn, isScanning else {
                appState.setBLEError(Self.unavailableMessage(cbLink.state))
                return nil
            }
            if let match = DiscoveredScooter.preferred(in: discovered, serial: serial, savedName: savedName,
                                                       savedID: savedID) {
                return match
            }
        }
        // A paired scooter connects directly; another rider's advertisement never interrupts it.
        if let savedID { return DiscoveredScooter(id: savedID, localName: savedName) }
        choices = discovered.filter { $0.resemblesScooter || $0.matches(serial) || $0.matches(savedName) }
        if !choices.isEmpty || discovered.contains(where: { $0.name != nil }) {
            showingChoices = true
            appState.setBLEError("Choose your scooter below or bring it closer.")
        } else {
            let status = discovered.isEmpty ? "No nearby scooters detected." : "No matching scooter appeared."
            appState.setBLEError(status + " Wake your scooter, close Segway Mobility, and tap Connect.")
        }
        return nil
    }

    private static func label(for state: CBManagerState) -> String {
        BLEDiagnosticStore.bluetoothLabel(for: state)
    }
    #endif
}
