import Foundation
#if canImport(CoreBluetooth)
import CoreBluetooth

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
        let isConnected = peripheral.state == .connected
        let id = peripheral.identifier, uuid = characteristic.uuid.uuidString
        MainActor.assumeIsolated {
            guard id == activePeripheral?.identifier, uuid == notifyChar?.uuid.uuidString, let session = activeSession else { return }
            guard ok, let value else {
                if !isConnected { emit(session, .failed(.disconnected)) }
                return
            }
            emit(session, .received(value))
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        let ok = error == nil, isConnected = peripheral.state == .connected
        let id = peripheral.identifier, uuid = characteristic.uuid.uuidString
        MainActor.assumeIsolated {
            guard id == activePeripheral?.identifier, uuid == writeChar?.uuid.uuidString, let session = activeSession else { return }
            if ok { emit(session, .wrote) }
            else { emit(session, isConnected ? .writeFailed : .failed(.disconnected)) }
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
