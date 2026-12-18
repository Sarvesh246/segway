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
    var autoConnectEnabled = true
    var connectionPhase: BLEConnectionPhase = .disconnected
    private var monitorTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var activeSerial: Data?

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
            if state != .poweredOn {
                self?.isScanning = false
                self?.connectionPhase = state == .unauthorized ? .permissionDenied : .unavailable
            }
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

    func connect(to deviceID: UUID? = nil, appState: AppState, silentIfUnpaired: Bool = false, retrying: Bool = false) async {
        #if canImport(CoreBluetooth)
        guard !isConnecting, !appState.isBLEConnected, !appState.ride.data.moving else { return }
        if !retrying { cancelAutoReconnect() }
        appState.attachBLEActor(actor)
        appState.setBLEError(nil)
        link.onRSSI = { [weak appState, actor] rssi in
            appState?.ride.proximity.ingestRSSI(rssi)
            Task { await actor.ingestSignalQuality(rssi: rssi) }
        }

        let credentials = KeychainCredentialStore.shared
        guard let pairing = try? credentials.loadBLEPairing() else {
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
        var lastError: (any Error)?
        for attempt in 0..<3 {
            guard !Task.isCancelled, !appState.ride.data.moving else { return }
            do {
                connectionPhase = .connecting
                try await actor.connect(device: targetID, pairing: resolved)
                try? credentials.setPeripheralUUID(targetID)
                if let name = target.name { try? credentials.setString(name, for: .bleName) }
                connectionPhase = .synchronizing
                appState.markBLEConnected()
                startSessionMonitor(appState: appState)
                return
            } catch {
                lastError = error
                if !Self.shouldRetryConnect(error) || attempt == 2 { break }
                try? await Task.sleep(for: .milliseconds(attempt == 0 ? 800 : 1500))
            }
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
        let scanSteps = savedID == nil ? 45 : 8
        for _ in 0..<scanSteps {
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return nil }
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
        if let savedID, link.hasPeripheral(id: savedID) {
            return DiscoveredScooter(id: savedID, localName: savedName)
        }
        choices = discovered.filter { $0.resemblesScooter || $0.matches(serial) || $0.matches(savedName) }
        if !choices.isEmpty || (savedID == nil && discovered.contains(where: { $0.name != nil })) {
            showingChoices = true
            appState.setBLEError("Choose your scooter below or bring it closer.")
        } else if let savedID {
            return DiscoveredScooter(id: savedID, localName: savedName)
        } else {
            let status = discovered.isEmpty ? "No nearby scooters detected." : "No matching scooter appeared."
            appState.setBLEError(status + " Wake your scooter, close Segway Mobility, and tap Connect.")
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
                        connectionPhase = .reconnecting
                        appState.handleBLEDisconnected(reason: "Scooter connection closed.")
                        scheduleAutoReconnect(appState: appState)
                    }
                    return
                }
                guard appState.isBLEConnected else { return }
                let diag = BLEDiagnosticStore.shared.snapshot()
                connectionPhase = sample.isScooterAwake.live == nil ? .synchronizing : (diag.phase == .degraded ? .degraded : .healthy)
                if sample != appState.ride.data.telemetry {
                    appState.applyLiveTelemetry(sample, tx: tx, rx: rx, rttMs: rtt)
                    if let serial = activeSerial { VehicleStateCache.save(sample, serial: serial) }
                } else if tx != appState.txCounter.live || rx != appState.rxCounter.live {
                    appState.updateBLECounters(tx: tx, rx: rx)
                }
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            }
        }
    }

    private func scheduleAutoReconnect(appState: AppState) {
        guard autoConnectEnabled, (appState.releasePauseUntil ?? .distantPast) <= Date(), !appState.ride.data.moving else { return }
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self, weak appState] in
            let schedule = [2, 4, 8, 15, 25, 30] + Array(repeating: 45, count: 12)
            for (idx, base) in schedule.enumerated() {
                let jitter = Double.random(in: 0...0.8)
                try? await Task.sleep(for: .seconds(Double(base) + jitter))
                guard let self, let appState, !Task.isCancelled, autoConnectEnabled, !appState.isBLEConnected,
                      !isConnecting, (appState.releasePauseUntil ?? .distantPast) <= Date(), !appState.ride.data.moving else { return }
                connectionPhase = idx >= 3 ? .outOfRange : .reconnecting
                BLEDiagnosticStore.shared.update { $0.reconnectCount += 1; $0.phase = connectionPhase }
                await connect(appState: appState, silentIfUnpaired: true, retrying: true)
                if appState.isBLEConnected { return }
            }
        }
    }

    private static func label(for state: CBManagerState) -> String {
        BLEDiagnosticStore.bluetoothLabel(for: state)
    }
    #endif
}
