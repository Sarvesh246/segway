import Foundation

/// Produces one clean, smooth outer boundary polygon ("Explore Bubble") from ReachabilityEngine
/// or a physics-adjusted range perimeter fallback when outside the local OSM pathway graph.
enum ExploreBubbleBuilder {
    struct Bubble: Equatable, Sendable {
        let envelope: ReachabilityEnvelope
        let radiusMiles: ProvenancedValue<Double>
        let mode: ReachMode
    }

    static let detourFactor = 1.25

    static func build(
        origin: GeoCoordinate,
        bands: TripMapSnapshot.Bands?,
        fallbackOneWayMiles: ProvenancedValue<Double>,
        mode: ReachMode
    ) -> Bubble? {
        guard origin.isValid else { return nil }
        if let realistic = bands?.realistic,
           let rawPoints = realistic.boundary.value,
           rawPoints.count >= 3 {
            // Smooth the contour itself; a convex hull would fill in places the streets can't reach.
            let smooth = chaikinSmooth(rawPoints.filter(\.isValid), iterations: 2)
            if smooth.count >= 3 {
                let env = ReachabilityEnvelope(
                    origin: origin,
                    boundary: realistic.boundary.map { _ in smooth },
                    maximumDistanceMiles: realistic.maximumDistanceMiles,
                    energyBudgetWh: realistic.energyBudgetWh,
                    reserveSoCPercent: realistic.reserveSoCPercent
                )
                return Bubble(envelope: env, radiusMiles: realistic.maximumDistanceMiles, mode: mode)
            }
        }

        // Physics-adjusted range perimeter fallback when outside local OSM graph.
        guard let oneWay = fallbackOneWayMiles.value, oneWay > 0.05 else { return nil }
        // Streets wander about 25% further than a straight line.
        let straight = oneWay / detourFactor
        let radiusMiles = mode == .roundTrip ? straight * 0.5 : straight
        let radiusMeters = radiusMiles * EnergyPredictor.metersPerMile
        let ring = circlePerimeter(around: origin, radiusMeters: radiusMeters, vertices: 36)
        let env = ReachabilityEnvelope(
            origin: origin,
            boundary: .estimated(ring, confidence: 0.35, sampleCount: 0),
            maximumDistanceMiles: .estimated(radiusMiles, confidence: 0.35, sampleCount: 0),
            energyBudgetWh: .unavailable(reason: "Physics perimeter fallback"),
            reserveSoCPercent: .unavailable(reason: "Physics perimeter fallback")
        )
        return Bubble(envelope: env, radiusMiles: env.maximumDistanceMiles, mode: mode)
    }

    static func circlePerimeter(around center: GeoCoordinate, radiusMeters: Double, vertices: Int = 36) -> [GeoCoordinate] {
        guard center.isValid, radiusMeters > 0, vertices >= 6 else { return [] }
        return (0..<vertices).map { i in
            let bearing = (Double(i) / Double(vertices)) * 360.0
            return center.offset(meters: radiusMeters, bearingDegrees: bearing)
        }
    }

    private static func chaikinSmooth(_ ring: [GeoCoordinate], iterations: Int) -> [GeoCoordinate] {
        guard ring.count >= 3 else { return ring }
        var current = ring
        for _ in 0..<iterations {
            var next: [GeoCoordinate] = []
            next.reserveCapacity(current.count * 2)
            for i in current.indices {
                let a = current[i]
                let b = current[(i + 1) % current.count]
                next.append(GeoCoordinate(
                    latitude: a.latitude * 0.75 + b.latitude * 0.25,
                    longitude: a.longitude * 0.75 + b.longitude * 0.25
                ))
                next.append(GeoCoordinate(
                    latitude: a.latitude * 0.25 + b.latitude * 0.75,
                    longitude: a.longitude * 0.25 + b.longitude * 0.75
                ))
            }
            current = next
        }
        return current
    }
}
