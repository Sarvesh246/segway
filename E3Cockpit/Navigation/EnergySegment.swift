import Foundation

struct EnergySegment: Sendable {
    let from, to: GeoCoordinate
    let horizontalMeters, startMeters, endMeters, startFraction, fraction: Double
    let stops: Int
    let departure: Date
    let rise: P3<Double>
    let points: [GeoCoordinate]

    static func make(for trace: RideTrace) -> [Self]? {
        let stations = trace.stations
        guard stations.count >= 2, stations.first?.alongMeters == 0,
              let length = stations.last?.alongMeters, length.isFinite, length > 0,
              stations.allSatisfy({ $0.point.isValid && $0.alongMeters.isFinite }),
              zip(stations, stations.dropFirst()).allSatisfy({ $0.alongMeters < $1.alongMeters }),
              trace.departure.timeIntervalSinceReferenceDate.isFinite else { return nil }

        let stops = Set(trace.stopOffsetsMeters.filter { $0 > 0 && $0 < length })
        let shape = RouteShape(trace.polyline)
        let outbound = zip(stations, stations.dropFirst()).map { from, to in
            let points = shape?.clip(from.alongMeters, to.alongMeters) ?? [from.point, to.point]
            return segment(from: from, to: to, length: length, stops: stops,
                           departure: trace.departure, reversed: false, points: points)
        }
        guard let departure = trace.returnDeparture else { return outbound }
        guard departure >= trace.departure, departure.timeIntervalSinceReferenceDate.isFinite,
              (2 * length).isFinite else { return nil }
        let returnStops = Set(stops.map { length - $0 })
        let inbound = zip(stations.reversed(), stations.dropLast().reversed()).enumerated().map { index, pair in
            segment(from: pair.0, to: pair.1, length: length, stops: returnStops,
                    departure: departure, reversed: true, points: outbound[outbound.count - 1 - index].points.reversed())
        }
        return outbound + inbound
    }

    static func headwindMPH(_ weather: WeatherSample, from: GeoCoordinate, to: GeoCoordinate) -> Double {
        guard weather.windMPH > 0 else { return 0 }
        let radians = Double.pi / 180
        let lat1 = from.latitude * radians
        let lat2 = to.latitude * radians
        let lonDelta = (to.longitude - from.longitude) * radians
        let east = sin(lonDelta) * cos(lat2)
        let north = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(lonDelta)
        guard east != 0 || north != 0 else { return 0 }
        let rideBearing = atan2(east, north)
        return weather.windMPH * cos(weather.windFromDegrees * radians - rideBearing)
    }

    private static func segment(from: Station, to: Station, length: Double, stops: Set<Double>,
                                departure: Date, reversed: Bool, points: [GeoCoordinate]) -> Self {
        let start = reversed ? length - from.alongMeters : from.alongMeters
        let end = reversed ? length - to.alongMeters : to.alongMeters
        let horizontal = abs(to.alongMeters - from.alongMeters)
        let legOffset = reversed ? length : 0
        let rise: P3<Double>
        if let a = from.height.value?.meters, let b = to.height.value?.meters, (b - a).isFinite {
            rise = energyEstimate(b - a, from: [from.height.provenance, to.height.provenance])
        } else {
            rise = .unavailable(reason: "Missing or invalid station height")
        }
        return Self(from: from.point, to: to.point, horizontalMeters: horizontal,
                    startMeters: legOffset + start, endMeters: legOffset + end,
                    startFraction: start / length, fraction: horizontal / length,
                    stops: stops.count { $0 > start && $0 <= end },
                    departure: departure, rise: rise, points: points)
    }
}

private struct RouteShape {
    let points: [GeoCoordinate]
    let offsets: [Double]

    init?(_ points: [GeoCoordinate]) {
        guard points.count >= 2, points.allSatisfy(\.isValid) else { return nil }
        self.points = points
        var offsets = [0.0]
        for (a, b) in zip(points, points.dropFirst()) {
            offsets.append(offsets[offsets.count - 1] + a.distance(to: b))
        }
        self.offsets = offsets
    }

    func clip(_ start: Double, _ end: Double) -> [GeoCoordinate] {
        [point(at: start)] + points.indices.filter { offsets[$0] > start && offsets[$0] < end }
            .map { points[$0] } + [point(at: end)]
    }

    private func point(at offset: Double) -> GeoCoordinate {
        guard let next = offsets.firstIndex(where: { $0 >= offset }) else { return points[points.count - 1] }
        guard next > 0, offsets[next] > offsets[next - 1] else { return points[next] }
        let fraction = (offset - offsets[next - 1]) / (offsets[next] - offsets[next - 1])
        return PolylineCodec.interpolateGreatCircle(from: points[next - 1], to: points[next], fraction: fraction)
    }
}

func energyEstimate<T: Sendable>(_ value: T, from evidence: [DataProvenance] = []) -> P3<T> {
    var oldest: Date?
    var confidence = 1.0
    var samples: Int?
    for source in evidence {
        switch source {
        case .stale(let date):
            oldest = min(oldest ?? date, date)
        case .estimated(let strength, let count) where count > 0 && (0...1).contains(strength):
            confidence = min(confidence, strength)
            samples = min(samples ?? count, count)
        default:
            break
        }
    }
    if let oldest { return .stale(value, lastMeasured: oldest) }
    return .estimated(value, confidence: samples == nil ? 0 : confidence, sampleCount: samples ?? 0)
}
