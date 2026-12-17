import Foundation

/// Produces one clean, smooth outer boundary polygon ("Explore Bubble") from ReachabilityEngine
/// or a physics-adjusted range perimeter fallback when outside the local OSM pathway graph.
enum ExploreBubbleBuilder {
    struct Bubble: Equatable, Sendable {
        let envelope: ReachabilityEnvelope
        let radiusMiles: ProvenancedValue<Double>
        let mode: ReachMode
    }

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
            let hull = convexHull(rawPoints.filter(\.isValid))
            let smooth = chaikinSmooth(hull, iterations: 2)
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
        let radiusMiles = mode == .roundTrip ? oneWay * 0.5 : oneWay
        let radiusMeters = radiusMiles * EnergyPredictor.metersPerMile
        let ring = circlePerimeter(around: origin, radiusMeters: radiusMeters, vertices: 36)
        let prov = DataProvenance.estimated(confidence: 0.35, sampleCount: 0)
        let env = ReachabilityEnvelope(
            origin: origin,
            boundary: ProvenancedValue(value: ring, provenance: prov),
            maximumDistanceMiles: ProvenancedValue(value: radiusMiles, provenance: prov),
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

    /// Andrew's monotone chain convex hull to eliminate stray internal/radial spikes.
    static func convexHull(_ points: [GeoCoordinate]) -> [GeoCoordinate] {
        let sorted = points.sorted {
            $0.longitude != $1.longitude ? $0.longitude < $1.longitude : $0.latitude < $1.latitude
        }
        guard sorted.count >= 3 else { return sorted }
        func cross(_ o: GeoCoordinate, _ a: GeoCoordinate, _ b: GeoCoordinate) -> Double {
            (a.longitude - o.longitude) * (b.latitude - o.latitude)
                - (a.latitude - o.latitude) * (b.longitude - o.longitude)
        }
        var lower: [GeoCoordinate] = []
        for p in sorted {
            while lower.count >= 2, cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 {
                lower.removeLast()
            }
            lower.append(p)
        }
        var upper: [GeoCoordinate] = []
        for p in sorted.reversed() {
            while upper.count >= 2, cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 {
                upper.removeLast()
            }
            upper.append(p)
        }
        lower.removeLast()
        upper.removeLast()
        return lower + upper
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
