import Foundation
#if canImport(CoreBluetooth)
import CoreBluetooth

struct DiscoveredScooter: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let rssi: Int
}

@MainActor
final class CoreBluetoothGATTLink: NSObject, GATTLink {
    private static let hospitalityService = CBUUID(string: "6E400001-0000-0000-006E-696E65626F74")
    private static let hospitalityWrite = CBUUID(string: "6E400002-0000-0000-006E-696E65626F74")
    private static let hospitalityNotify = CBUUID(string: "6E400004-0000-0000-006E-696E65626F74")
    private static let nordicService = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let nordicWrite = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let nordicNotify = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")

    private var central: CBCentralManager!
    private var continuation: AsyncStream<(UUID, LinkEvent)>.Continuation?
    private(set) lazy var events: AsyncStream<(UUID, LinkEvent)> = AsyncStream { [weak self] in self?.continuation = $0 }

    private var peripherals: [UUID: CBPeripheral] = [:]
    private var discovered: [UUID: DiscoveredScooter] = [:]
    private var activePeripheral: CBPeripheral?
    private var activeSession: UUID?
    private var pendingConnect: (device: UUID, session: UUID)?
    private var writeChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var writeWithResponse = true
    private var rssiTimer: Task<Void, Never>?

    var onScanUpdate: (([DiscoveredScooter]) -> Void)?
    var onStateChange: ((CBManagerState) -> Void)?
    var onRSSI: ((Int) -> Void)?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    var state: CBManagerState { central.state }

    func knownName(for id: UUID) -> String? {
        guard state == .poweredOn else { return nil }
        return central.retrievePeripherals(withIdentifiers: [id]).first?.name
    }
    func startScan() {
        guard central.state == .poweredOn else { return }
        discovered.removeAll()
        onScanUpdate?([])
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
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
        if let peripheral = peripherals[device] ?? central.retrievePeripherals(withIdentifiers: [device]).first {
            peripherals[device] = peripheral; activePeripheral = peripheral; peripheral.delegate = self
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
        let rssiValue = RSSI.intValue
        MainActor.assumeIsolated {
            let p = box.value
            let name = localName ?? p.name ?? "BLE Device"
            peripherals[p.identifier] = p
            discovered[p.identifier] = DiscoveredScooter(id: p.identifier, name: name, rssi: rssiValue)
            onScanUpdate?(discovered.values.sorted { $0.rssi > $1.rssi })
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
            p.discoverServices([Self.hospitalityService, Self.nordicService])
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
            let preferred = services.first { $0.uuid == Self.hospitalityService }
                ?? services.first { $0.uuid == Self.nordicService }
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
            let custom = sBox.value.uuid == Self.hospitalityService
            writeChar = chars.first { $0.uuid == (custom ? Self.hospitalityWrite : Self.nordicWrite) }
            notifyChar = chars.first { $0.uuid == (custom ? Self.hospitalityNotify : Self.nordicNotify) }
            guard let writeChar, let notifyChar,
                  !writeChar.properties.intersection([.write, .writeWithoutResponse]).isEmpty,
                  !notifyChar.properties.intersection([.notify, .indicate]).isEmpty else {
                emit(session, .failed(.unavailable)); return
            }
            writeWithResponse = writeChar.properties.contains(.write)
            pBox.value.setNotifyValue(true, for: notifyChar)
        }
    }
    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: (any Error)?) {
        let pBox = Box(value: peripheral)
        let uuid = characteristic.uuid.uuidString
        let notifying = characteristic.isNotifying
        let ok = error == nil
        MainActor.assumeIsolated {
            guard pBox.value === activePeripheral, let session = activeSession, uuid == notifyChar?.uuid.uuidString else { return }
            guard ok, notifying else { emit(session, .failed(.unavailable)); return }
            let type: CBCharacteristicWriteType = writeWithResponse ? .withResponse : .withoutResponse
            let maxBytes = pBox.value.maximumWriteValueLength(for: type)
            emit(session, .ready(maxWriteBytes: maxBytes, withResponse: writeWithResponse))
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
