import Foundation
#if canImport(CoreBluetooth)
import CoreBluetooth

@MainActor
final class CoreBluetoothGATTLink: NSObject, BackgroundGATTLink {
    static let hospitalityWrite = CBUUID(string: "6E400002-0000-0000-006E-696E65626F74")
    static let hospitalityNotify = CBUUID(string: "6E400004-0000-0000-006E-696E65626F74")
    static let nordicWrite = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    static let nordicNotify = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")

    private var central: CBCentralManager!
    private var continuation: AsyncStream<(UUID, LinkEvent)>.Continuation?
    private(set) lazy var events: AsyncStream<(UUID, LinkEvent)> = AsyncStream { [weak self] in self?.continuation = $0 }

    let discovery = ScooterDiscovery()
    var activePeripheral: CBPeripheral?
    var activeSession: UUID?
    private var pendingConnect: (device: UUID, session: UUID)?
    private var pendingBackgroundDevice: UUID?
    private var explicitDisconnectSession: UUID?
    var writeChar: CBCharacteristic?
    var notifyChar: CBCharacteristic?
    var writeWithResponse = true
    var pendingResubscribe = false
    private var rssiTimer: Task<Void, Never>?

    var onStateChange: ((CBManagerState) -> Void)?
    var onRSSI: ((Int) -> Void)?
    var onRestoredPeripheral: ((UUID, CBPeripheralState) -> Void)?
    var onUnexpectedDisconnect: ((UUID) -> Void)?
    var onBackgroundConnect: ((UUID) -> Void)?

    override init() {
        super.init()
        central = CBCentralManager(
            delegate: self,
            queue: .main,
            options: [CBCentralManagerOptionRestoreIdentifierKey: "com.e3cockpit.ble.central"]
        )
    }

    var state: CBManagerState { central.state }

    func hasPeripheral(id: UUID) -> Bool {
        discovery.peripherals[id] != nil
            || !central.retrievePeripherals(withIdentifiers: [id]).isEmpty
            || central.retrieveConnectedPeripherals(withServices: ScooterDiscovery.services).contains { $0.identifier == id }
    }

    func startScan() {
        guard state == .poweredOn else { return }
        discovery.scan(central)
    }
    func stopScan() { central.stopScan() }

    func connect(device: UUID, session: UUID) {
        activeSession = session
        writeChar = nil
        notifyChar = nil
        guard central.state == .poweredOn else {
            pendingConnect = (device, session)
            if central.state == .unauthorized || central.state == .unsupported || central.state == .poweredOff {
                emit(session, .failed(.unavailable))
            }
            return
        }
        beginConnect(device: device, session: session)
    }

    func write(_ chunk: Data, session: UUID) -> Bool {
        guard session == activeSession, let peripheral = activePeripheral, let writeChar else { return false }
        let type: CBCharacteristicWriteType = writeWithResponse ? .withResponse : .withoutResponse
        if !writeWithResponse, !peripheral.canSendWriteWithoutResponse { return false }
        peripheral.writeValue(chunk, for: writeChar, type: type)
        return true
    }

    func disconnect(session: UUID) {
        guard session == activeSession else { return }
        if pendingConnect != nil { stopScan() }
        pendingConnect = nil; pendingBackgroundDevice = nil
        rssiTimer?.cancel(); rssiTimer = nil
        explicitDisconnectSession = session
        if central.state == .poweredOn, let peripheral = activePeripheral {
            central.cancelPeripheralConnection(peripheral)
        } else {
            // No disconnect callback arrives when Bluetooth is off, so close the session here.
            explicitDisconnectSession = nil; activeSession = nil; activePeripheral = nil
            writeChar = nil; notifyChar = nil
            emit(session, .closed)
        }
    }

    func pauseRSSIPoll() {
        rssiTimer?.cancel()
        rssiTimer = nil
    }

    func resumeRSSIPoll() {
        guard activePeripheral?.state == .connected else { return }
        startRSSIPoll()
    }

    func queuePendingBackgroundConnect(device: UUID) {
        guard central.state == .poweredOn, activeSession == nil else { return }
        guard let peripheral = discovery.peripherals[device] ?? central.retrievePeripherals(withIdentifiers: [device]).first else {
            return
        }
        activePeripheral = peripheral
        peripheral.delegate = self
        if peripheral.state == .connected {
            onBackgroundConnect?(peripheral.identifier)
        } else {
            pendingBackgroundDevice = peripheral.identifier
            central.connect(peripheral, options: [CBConnectPeripheralOptionNotifyOnConnectionKey: true])
        }
    }

    private func beginConnect(device: UUID, session: UUID) {
        pendingConnect = nil
        pendingBackgroundDevice = nil
        if let peripheral = discovery.peripherals[device] ?? central.retrievePeripherals(withIdentifiers: [device]).first {
            activePeripheral = peripheral; peripheral.delegate = self
            central.stopScan()
            if peripheral.state == .connected {
                peripheral.discoverServices(ScooterDiscovery.services)
                startRSSIPoll()
            } else {
                central.connect(peripheral, options: [CBConnectPeripheralOptionNotifyOnConnectionKey: true])
            }
            return
        }
        pendingConnect = (device, session); startScan()
    }

    func emit(_ session: UUID, _ event: LinkEvent) { continuation?.yield((session, event)) }

    struct Box<T>: @unchecked Sendable { let value: T }
    private func startRSSIPoll() {
        rssiTimer?.cancel()
        rssiTimer = Task { [weak self] in
            while !Task.isCancelled {
                guard let p = self?.activePeripheral else { break }
                p.readRSSI()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

extension CoreBluetoothGATTLink: CBCentralManagerDelegate {
    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral]) ?? []
        let boxes = restored.map { Box(value: $0) }
        MainActor.assumeIsolated {
            let peripherals = boxes.map(\.value)
            peripherals.forEach { $0.delegate = self }
            guard let p = peripherals.first(where: { $0.state == .connected })
                ?? peripherals.first(where: { $0.state == .connecting })
                ?? peripherals.first else { return }
            if activePeripheral == nil {
                activePeripheral = p
                p.delegate = self
            }
            if p.state == .connected {
                if activeSession != nil {
                    p.discoverServices(ScooterDiscovery.services)
                    startRSSIPoll()
                }
            } else if p.state == .connecting, activeSession == nil {
                pendingBackgroundDevice = p.identifier
            }
            onRestoredPeripheral?(p.identifier, p.state)
        }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated {
            onStateChange?(state)
            if state == .poweredOn, let pending = pendingConnect, pending.session == activeSession {
                beginConnect(device: pending.device, session: pending.session)
            } else if [.poweredOff, .unauthorized, .unsupported].contains(state), let session = activeSession {
                pendingConnect = nil; emit(session, .failed(.unavailable))
            }
        }
    }
    nonisolated func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        let box = Box(value: peripheral)
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map(\.uuidString)
        MainActor.assumeIsolated {
            let p = box.value
            let supported = ScooterDiscovery.services.contains { services.contains($0.uuidString) }
            discovery.record(p, localName: localName, supported: supported)
            if let pending = pendingConnect, pending.device == p.identifier, pending.session == activeSession {
                beginConnect(device: pending.device, session: pending.session)
            }
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let box = Box(value: peripheral)
        MainActor.assumeIsolated {
            let p = box.value
            if p.identifier == pendingBackgroundDevice && activeSession == nil {
                pendingBackgroundDevice = nil
                activePeripheral = p
                p.delegate = self
                onBackgroundConnect?(p.identifier)
                return
            }
            guard p.identifier == activePeripheral?.identifier else { return }
            p.delegate = self
            p.discoverServices(ScooterDiscovery.services)
            startRSSIPoll()
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        let id = peripheral.identifier
        MainActor.assumeIsolated {
            guard id == activePeripheral?.identifier, let session = activeSession else { return }
            activePeripheral = nil; activeSession = nil; rssiTimer?.cancel()
            emit(session, .closed)
        }
    }
    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        let id = peripheral.identifier
        MainActor.assumeIsolated {
            guard id == activePeripheral?.identifier, let session = activeSession else { return }
            let wasExplicit = explicitDisconnectSession == session
            if wasExplicit { explicitDisconnectSession = nil }
            activePeripheral = nil; activeSession = nil; writeChar = nil; notifyChar = nil
            rssiTimer?.cancel(); rssiTimer = nil
            emit(session, .closed)
            if !wasExplicit { onUnexpectedDisconnect?(id) }
        }
    }
}
#endif
