import Foundation

struct RegisterSnapshot: Equatable, Sendable { let capturedAt: Date; let registers: [UInt8: Data] }

struct RegisterDiffRow: Identifiable, Equatable, Sendable {
    let address: UInt8, before: Data, after: Data
    var id: UInt8 { address }
    var changed: Bool { before != after }
}
