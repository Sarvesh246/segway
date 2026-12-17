import Foundation
#if canImport(CoreBluetooth)
import CoreBluetooth
#endif

struct DiscoveredScooter: Identifiable, Equatable, Sendable {
    let id: UUID
    var localName: String?
    var peripheralName: String?
    var hasService = false
    var name: String? { localName ?? peripheralName }

    private var names: [String] { [localName, peripheralName].compactMap { $0 } }

    func matches(_ expected: String?) -> Bool {
        guard let expected, !expected.isEmpty else { return false }
        return names.contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(expected) == .orderedSame
        }
    }

    var resemblesScooter: Bool {
        hasService || names.contains {
            let lower = $0.lowercased()
            return lower.contains("segway") || lower.contains("ninebot") || lower.hasPrefix("e3")
                || lower.hasPrefix("nb") || lower.hasPrefix("s1d")
        }
    }

    // Do not pick the nearest generic UART device. Multiple matches require a choice.
    static func preferred(in devices: [Self], serial: String, savedName: String?, savedID: UUID?) -> Self? {
        if let known = devices.first(where: { $0.id == savedID }) { return known }
        let exact = devices.filter { $0.matches(serial) }
        if !exact.isEmpty { return exact.count == 1 ? exact.first : nil }
        let named = devices.filter { $0.matches(savedName) }
        return named.count == 1 ? named.first : nil
    }

    func handshakeName(fallback: Data) -> Data {
        guard let name, !name.isEmpty else { return fallback }
        return Data(name.utf8)
    }
}

#if canImport(CoreBluetooth)
@MainActor
final class ScooterDiscovery {
    static let custom = CBUUID(string: "6E400001-0000-0000-006E-696E65626F74")
    static let nordic = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    static var services: [CBUUID] { [custom, nordic] }
    private(set) var peripherals: [UUID: CBPeripheral] = [:]
    private var devices: [UUID: DiscoveredScooter] = [:]
    var onUpdate: (([DiscoveredScooter]) -> Void)?

    func scan(_ central: CBCentralManager) {
        peripherals.removeAll()
        devices.removeAll()
        onUpdate?([])
        for peripheral in central.retrieveConnectedPeripherals(withServices: Self.services) {
            record(peripheral, localName: nil, supported: true)
        }
        // Some scooters expose the serial only on a later advertisement, without service UUIDs.
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    func record(_ peripheral: CBPeripheral, localName: String?, supported: Bool) {
        let id = peripheral.identifier
        let previous = devices[id]
        let advertised = localName.flatMap { $0.isEmpty ? nil : $0 }
        let device = DiscoveredScooter(id: id, localName: advertised ?? previous?.localName,
                                       peripheralName: peripheral.name ?? previous?.peripheralName,
                                       hasService: supported || previous?.hasService == true)
        guard previous != device else { return }
        peripherals[id] = peripheral
        devices[id] = device
        onUpdate?(devices.values.sorted { ($0.name ?? "") < ($1.name ?? "") })
    }
}
#endif
