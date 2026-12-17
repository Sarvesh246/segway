import Foundation

struct PathArc: Sendable {
    let id, tail, head: Int
    /// Set only when a mid-arc reversal onto this directed arc is legal.
    let reverseID: Int?
    let points: [GeoCoordinate]
    let meters, seconds, meanWh, sigmaWh: P3<Double>
    let samples: Int
}

struct AccessCost: Sendable {
    let rack: RackTarget
    let rideMeters, rideSeconds, walkIn, walkBack, wh: P3<Double>
    let arcIDs: [Int]
}

/// An immutable, local snapshot with legal directed paths and a validated origin snap.
protocol LocalCosts: Sendable {
    var revision: UUID { get }
    var originNode: Int { get }
    var completeCoverage: Bool { get }
    func arcs(mode: RideMode) throws -> [PathArc]
    func access(from previous: RackTarget?, to stop: StopNode, mode: RideMode) throws -> AccessCost
}
