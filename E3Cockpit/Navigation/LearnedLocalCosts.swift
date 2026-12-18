import Foundation

/// Applies the rider's learned per-leg consumption to local planning costs.
struct LearnedLocalCosts: LocalCosts {
    let base: any LocalCosts
    let learning: any EnergyLearning
    let origin: GeoCoordinate

    var revision: UUID { base.revision }
    var originNode: Int { base.originNode }
    var completeCoverage: Bool { base.completeCoverage }

    func arcs(mode: RideMode) throws -> [PathArc] { try base.arcs(mode: mode) }

    func access(from previous: RackTarget?, to stop: StopNode, mode: RideMode) throws -> AccessCost {
        let cost = try base.access(from: previous, to: stop, mode: mode)
        let multiplier = learning.multiplier(from: previous?.coordinate ?? origin, to: cost.rack.coordinate, mode: mode)
        guard let factor = multiplier.value, factor.isFinite, factor > 0, factor != 1 else { return cost }
        return AccessCost(rack: cost.rack, rideMeters: cost.rideMeters, rideSeconds: cost.rideSeconds,
                          walkIn: cost.walkIn, walkBack: cost.walkBack, wh: cost.wh.map { $0 * factor },
                          arcIDs: cost.arcIDs)
    }
}
