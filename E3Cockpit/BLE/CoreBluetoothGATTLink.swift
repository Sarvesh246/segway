import Foundation
#if canImport(CoreBluetooth)
import CoreBluetooth

@MainActor
final class CoreBluetoothGATTLink: NSObject, GATTLink {
    private static let hospitalityWrite = CBUUID(string: "6E400002-0000-0000-006E-696E65626F74")
    private static let hospitalityNotify = CBUUID(string: "6E400004-0000-0000-006E-696E65626F74")
    private static let nordicWrite = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let nordicNotify = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")

    private var central: CBCentralManager!
    private var continuation: AsyncStream<(UUID, LinkEvent)>.Continuation?
    private(set) lazy var events: AsyncStream<(UUID, LinkEvent)> = AsyncStream { [weak self] in self?.continuation = $0 }

    let discovery = ScooterDiscovery()
    private var activePeripheral: CBPeripheral?
    private var activeSession: UUID?
    private var pendingConnect: (device: UUID, session: UUID)?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var writeWithResponse = true
    private var pendingResubscribe = false
    private var rssiTimer: Task<Void, Never>?

    var onStateChange: ((CBManagerState) -> Void)?
    var onRSSI: ((Int) -> Void)?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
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
        pendingConnect = nil; rssiTimer?.cancel(); rssiTimer = nil
        if let peripheral = activePeripheral { central.cancelPeripheralConnection(peripheral) }
        else { activeSession = nil; emit(session, .closed) }
    }

    private func beginConnect(device: UUID, session: UUID) {
        pendingConnect = nil
        if let peripheral = discovery.peripherals[device] ?? central.retrievePeripherals(withIdentifiers: [device]).first {
            activePeripheral = peripheral; peripheral.delegate = self
            central.stopScan(); central.connect(peripheral, options: nil)
            return
        }
        pendingConnect = (device, session); startScan()
    }

    private func emit(_ session: UUID, _ event: LinkEvent) { continuation?.yield((session, event)) }

    private struct Box<T>: @unchecked Sendable { let value: T }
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
            activePeripheral = nil; activeSession = nil; writeChar = nil; notifyChar = nil; rssiTimer?.cancel()
            emit(session, .closed)
        }
    }
}

extension CoreBluetoothGATTLink: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        let box = Box(value: peripheral)
        let ok = error == nil
        MainActor.assumeIsolated {
            let p = box.value
            guard p === activePeripheral else { return }
            guard ok, let session = activeSession, let services = p.services, !services.isEmpty else {
                if let session = activeSession { emit(session, .failed(.unavailable)) }
                return
            }
            let preferred = services.first { $0.uuid == ScooterDiscovery.custom }
                ?? services.first { $0.uuid == ScooterDiscovery.nordic }
            guard let preferred else { emit(session, .failed(.unavailable)); return }
            p.discoverCharacteristics(nil, for: preferred)
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        let pBox = Box(value: peripheral)
        let sBox = Box(value: service)
        let ok = error == nil
        MainActor.assumeIsolated {
            guard pBox.value === activePeripheral else { return }
            guard ok, let session = activeSession, let chars = sBox.value.characteristics else {
                if let session = activeSession { emit(session, .failed(.unavailable)) }
                return
            }
            let custom = sBox.value.uuid == ScooterDiscovery.custom
            writeChar = chars.first { $0.uuid == (custom ? Self.hospitalityWrite : Self.nordicWrite) }
            notifyChar = chars.first { $0.uuid == (custom ? Self.hospitalityNotify : Self.nordicNotify) }
            guard let writeChar, let notifyChar,
                  !writeChar.properties.intersection([.write, .writeWithoutResponse]).isEmpty,
                  !notifyChar.properties.intersection([.notify, .indicate]).isEmpty else {
                emit(session, .failed(.unavailable)); return
            }
            writeWithResponse = writeChar.properties.contains(.write)
            pendingResubscribe = notifyChar.isNotifying
            pBox.value.setNotifyValue(!notifyChar.isNotifying, for: notifyChar)
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: (any Error)?) {
        let pBox = Box(value: peripheral), uuid = characteristic.uuid.uuidString
        let notifying = characteristic.isNotifying, ok = error == nil
        MainActor.assumeIsolated {
            guard pBox.value === activePeripheral, let session = activeSession, uuid == notifyChar?.uuid.uuidString else { return }
            if pendingResubscribe && !notifying {
                pendingResubscribe = false
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(250))
                    guard let self, let p = self.activePeripheral, let char = self.notifyChar,
                          session == self.activeSession else { return }
                    p.setNotifyValue(true, for: char)
                }
                return
            }
            guard ok, notifying else { emit(session, .failed(.unavailable)); return }
            let type: CBCharacteristicWriteType = writeWithResponse ? .withResponse : .withoutResponse
            emit(session, .ready(maxWriteBytes: pBox.value.maximumWriteValueLength(for: type), withResponse: writeWithResponse))
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        let value = characteristic.value
        let ok = error == nil
        let id = peripheral.identifier, uuid = characteristic.uuid.uuidString
        MainActor.assumeIsolated {
            guard id == activePeripheral?.identifier, uuid == notifyChar?.uuid.uuidString, let session = activeSession else { return }
            guard ok, let value else { emit(session, .failed(.disconnected)); return }
            emit(session, .received(value))
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        let ok = error == nil, id = peripheral.identifier, uuid = characteristic.uuid.uuidString
        MainActor.assumeIsolated {
            guard id == activePeripheral?.identifier, uuid == writeChar?.uuid.uuidString, let session = activeSession else { return }
            emit(session, ok ? .wrote : .failed(.disconnected))
        }
    }
    nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        let id = peripheral.identifier
        MainActor.assumeIsolated { if id == activePeripheral?.identifier, let session = activeSession { emit(session, .writable) } }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: (any Error)?) {
        let value = RSSI.intValue; let ok = error == nil
        let id = peripheral.identifier
        MainActor.assumeIsolated { if id == activePeripheral?.identifier, ok, value != 127 { onRSSI?(value) } }
    }
}
#endif
