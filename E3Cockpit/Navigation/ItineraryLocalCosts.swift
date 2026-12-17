import Foundation

/// Lightweight local cost snapshot over an itinerary's coordinates and energy baselines.
struct ItineraryLocalCosts: LocalCosts {
    struct ResolvedRack: Sendable {
        let rack: RackTarget
        let walkSeconds: P3<TimeInterval>
    }

    let revision: UUID
    let originNode = 0
    let completeCoverage = true
    private let origin: GeoCoordinate
    private let stops: [StopNode]
    private let baselines: EnergyBaselines
    private let resolvedRacks: [UUID: ResolvedRack]

    init(
        revision: UUID = UUID(), origin: GeoCoordinate, stops: [StopNode],
        baselines: EnergyBaselines, resolvedRacks: [UUID: ResolvedRack] = [:]
    ) {
        self.revision = revision
        self.origin = origin
        self.stops = stops
        self.baselines = baselines
        self.resolvedRacks = resolvedRacks
    }

    func arcs(mode: RideMode) throws -> [PathArc] {
        guard origin.isValid else { throw NavigationFailure.noRoute }
        let rate = baselines[mode]
        let speedMPS = EnergyPredictor.speedMetersPerSecond(for: mode)
        var arcs: [PathArc] = []
        var nextID = 1

        // Build radial & ring arcs around origin so ReachabilityEngine can expand contours.
        let ringRadiiMeters: [Double] = [400, 900, 1_600, 2_400]
        let sectors = 8
        for (ringIdx, radius) in ringRadiiMeters.enumerated() {
            for sector in 0..<sectors {
                let angle = Double(sector) * (2 * .pi / Double(sectors))
                let target = offsetCoordinate(from: origin, meters: radius, bearingRadians: angle)
                let tail = ringIdx == 0 ? 0 : (ringIdx - 1) * sectors + sector + 1
                let head = ringIdx * sectors + sector + 1
                let fromPoint = ringIdx == 0 ? origin : offsetCoordinate(
                    from: origin, meters: ringRadiiMeters[ringIdx - 1], bearingRadians: angle
                )
                let segMeters = max(1, fromPoint.distance(to: target))
                let miles = segMeters / EnergyPredictor.metersPerMile
                let wh = rate.map { miles * $0 }
                let fwdID = nextID
                let revID = nextID + 1
                nextID += 2
                arcs.append(PathArc(
                    id: fwdID, tail: tail, head: head, reverseID: revID,
                    points: [fromPoint, target],
                    meters: est(segMeters), seconds: est(segMeters / speedMPS),
                    meanWh: wh, sigmaWh: wh.map { $0 * 0.15 }, samples: 1
                ))
                arcs.append(PathArc(
                    id: revID, tail: head, head: tail, reverseID: fwdID,
                    points: [target, fromPoint],
                    meters: est(segMeters), seconds: est(segMeters / speedMPS),
                    meanWh: wh, sigmaWh: wh.map { $0 * 0.15 }, samples: 1
                ))
            }
        }
        return arcs
    }

    func access(from previous: RackTarget?, to stop: StopNode, mode: RideMode) throws -> AccessCost {
        let start = previous?.coordinate ?? origin
        guard start.isValid, stop.coordinate.isValid else { throw NavigationFailure.noRoute }
        let resolved = resolvedRacks[stop.id]
        let rack = resolved?.rack ?? RackTarget(id: stop.preferredRackID ?? stop.id.uuidString, coordinate: stop.coordinate)
        let meters = max(1, start.distance(to: rack.coordinate))
        let speed = EnergyPredictor.speedMetersPerSecond(for: mode)
        let rate = baselines[mode]
        let wh = rate.map { (meters / EnergyPredictor.metersPerMile) * $0 }
        let walk = resolved?.walkSeconds ?? .estimated(
            max(0, rack.coordinate.distance(to: stop.coordinate)) * 1.25 / 1.3,
            confidence: 0.35, sampleCount: 0
        )
        return AccessCost(
            rack: rack,
            rideMeters: est(meters),
            rideSeconds: est(meters / speed),
            walkIn: walk,
            walkBack: walk,
            wh: wh,
            arcIDs: []
        )
    }

    private func offsetCoordinate(from coord: GeoCoordinate, meters: Double, bearingRadians: Double) -> GeoCoordinate {
        let dLat = (meters * cos(bearingRadians)) / 111_320.0
        let dLon = (meters * sin(bearingRadians)) / (111_320.0 * max(0.2, cos(coord.latitude * .pi / 180.0)))
        return GeoCoordinate(latitude: coord.latitude + dLat, longitude: coord.longitude + dLon)
    }

    private func est(_ value: Double, from provenance: DataProvenance? = nil) -> P3<Double> {
        if let provenance {
            return PlanningEvidence([provenance]).value(value)
        }
        return .estimated(value, confidence: 0.35, sampleCount: 0)
    }
}
