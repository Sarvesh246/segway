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
    private static let ffe0Service = CBUUID(string: "0000FFE0-0000-1000-8000-00805F9B34FB")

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

    func startScan() {
        guard central.state == .poweredOn else { return }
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
        pendingConnect = nil
        rssiTimer?.cancel()
        rssiTimer = nil
        if let peripheral = activePeripheral {
            central.cancelPeripheralConnection(peripheral)
        } else {
            activeSession = nil
            emit(session, .closed)
        }
    }

    private func beginConnect(device: UUID, session: UUID) {
        pendingConnect = nil
        if let peripheral = peripherals[device] ?? central.retrievePeripherals(withIdentifiers: [device]).first {
            peripherals[device] = peripheral
            activePeripheral = peripheral
            peripheral.delegate = self
            central.stopScan()
            central.connect(peripheral, options: nil)
            return
        }
        pendingConnect = (device, session)
        startScan()
    }

    private func emit(_ session: UUID, _ event: LinkEvent) { continuation?.yield((session, event)) }

    private func startRSSIPoll(for peripheral: CBPeripheral) {
        rssiTimer?.cancel()
        rssiTimer = Task { [weak self, weak peripheral] in
            while !Task.isCancelled {
                peripheral?.readRSSI()
                try? await Task.sleep(for: .seconds(3))
                if self?.activePeripheral == nil { break }
            }
        }
    }
}

extension CoreBluetoothGATTLink: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            onStateChange?(central.state)
            if central.state == .poweredOn, let pending = pendingConnect, pending.session == activeSession {
                beginConnect(device: pending.device, session: pending.session)
            } else if central.state == .poweredOff || central.state == .unauthorized || central.state == .unsupported,
                      let session = activeSession {
                pendingConnect = nil
                emit(session, .failed(.unavailable))
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any], rssi RSSI: NSNumber
    ) {
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let rssiValue = RSSI.intValue
        MainActor.assumeIsolated {
            let name = peripheral.name ?? localName ?? "BLE Device"
            peripherals[peripheral.identifier] = peripheral
            discovered[peripheral.identifier] = DiscoveredScooter(id: peripheral.identifier, name: name, rssi: rssiValue)
            onScanUpdate?(discovered.values.sorted { $0.rssi > $1.rssi })
            if let pending = pendingConnect, pending.device == peripheral.identifier, pending.session == activeSession {
                beginConnect(device: pending.device, session: pending.session)
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard peripheral.identifier == activePeripheral?.identifier else { return }
            peripheral.delegate = self
            peripheral.discoverServices([Self.hospitalityService, Self.nordicService, Self.ffe0Service])
            startRSSIPoll(for: peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        MainActor.assumeIsolated {
            guard peripheral.identifier == activePeripheral?.identifier, let session = activeSession else { return }
            activePeripheral = nil; activeSession = nil; rssiTimer?.cancel()
            emit(session, .failed(.disconnected))
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        MainActor.assumeIsolated {
            guard peripheral.identifier == activePeripheral?.identifier, let session = activeSession else { return }
            activePeripheral = nil; activeSession = nil; writeChar = nil; notifyChar = nil; rssiTimer?.cancel()
            emit(session, .closed)
        }
    }
}

extension CoreBluetoothGATTLink: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        MainActor.assumeIsolated {
            guard error == nil, let session = activeSession, let services = peripheral.services, !services.isEmpty else {
                if let session = activeSession { emit(session, .failed(.unavailable)) }
                return
            }
            let preferred = services.first { $0.uuid == Self.hospitalityService }
                ?? services.first { $0.uuid == Self.nordicService }
                ?? services.first { $0.uuid == Self.ffe0Service }
                ?? services.first
            if let service = preferred { peripheral.discoverCharacteristics(nil, for: service) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        MainActor.assumeIsolated {
            guard error == nil, let session = activeSession, let chars = service.characteristics else {
                if let session = activeSession { emit(session, .failed(.unavailable)) }
                return
            }
            writeChar = chars.first { $0.uuid == Self.hospitalityWrite || $0.uuid == Self.nordicWrite }
                ?? chars.first { $0.properties.contains(.write) || $0.properties.contains(.writeWithoutResponse) }
            notifyChar = chars.first { $0.uuid == Self.hospitalityNotify }
                ?? chars.first { $0.uuid == Self.nordicNotify && $0.properties.contains(.notify) }
                ?? chars.first { $0.properties.contains(.notify) || $0.properties.contains(.indicate) }
            guard let writeChar, let notifyChar else { emit(session, .failed(.unavailable)); return }
            writeWithResponse = !writeChar.properties.contains(.writeWithoutResponse) || writeChar.properties.contains(.write)
            peripheral.setNotifyValue(true, for: notifyChar)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: (any Error)?) {
        MainActor.assumeIsolated {
            guard let session = activeSession, characteristic.uuid == notifyChar?.uuid else { return }
            guard error == nil, characteristic.isNotifying else { emit(session, .failed(.unavailable)); return }
            let type: CBCharacteristicWriteType = writeWithResponse ? .withResponse : .withoutResponse
            let maxBytes = max(20, peripheral.maximumWriteValueLength(for: type))
            emit(session, .ready(maxWriteBytes: maxBytes, withResponse: writeWithResponse))
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        let value = characteristic.value
        MainActor.assumeIsolated {
            guard error == nil, let session = activeSession, let value else { return }
            emit(session, .received(value))
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        MainActor.assumeIsolated {
            guard let session = activeSession else { return }
            if error != nil { emit(session, .failed(.disconnected)) } else { emit(session, .wrote) }
        }
    }

    nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            if let session = activeSession { emit(session, .writable) }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: (any Error)?) {
        let value = RSSI.intValue
        MainActor.assumeIsolated {
            if error == nil, value != 127 { onRSSI?(value) }
        }
    }
}
#endif
