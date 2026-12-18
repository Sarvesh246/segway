import Foundation

enum RoadControlKind: String, Codable, Equatable, Sendable {
    case trafficSignal = "traffic_signals"
    case stopSign = "stop"
    case crosswalk = "crossing"
}

struct RoadControlFeature: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let kind: RoadControlKind
    let coordinate: GeoCoordinate
    /// Cumulative distance from the start of the active riding path.
    let distanceAlongRouteMeters: Double
}

struct RawRoadControlNode: Equatable, Sendable {
    let id: String
    let kind: RoadControlKind
    let coordinate: GeoCoordinate
}

protocol RoadControlFetching: Sendable {
    func fetchControls(along points: [GeoCoordinate]) async -> [RoadControlFeature]
}

/// Queries OpenStreetMap Overpass for real traffic lights, stop signs, and crosswalks along a route.
/// Fails gracefully to an empty array when offline or rate-limited so navigation never stalls or guesses.
struct OverpassRoadControlClient: RoadControlFetching {
    private let session: URLSession
    private let endpoint: URL
    private let timeoutSeconds: TimeInterval

    init(
        session: URLSession = .shared,
        endpoint: URL = URL(string: "https://overpass-api.de/api/interpreter")!,
        timeoutSeconds: TimeInterval = 6
    ) {
        self.session = session
        self.endpoint = endpoint
        self.timeoutSeconds = timeoutSeconds
    }

    func fetchControls(along points: [GeoCoordinate]) async -> [RoadControlFeature] {
        guard points.count >= 2, let bbox = Self.boundingBox(for: points, padDegrees: 0.0005) else {
            return []
        }
        // Skip oversized intercity boxes to stay polite to the free Overpass endpoint.
        guard (bbox.north - bbox.south) <= 0.25, (bbox.east - bbox.west) <= 0.25 else {
            return []
        }

        let query = """
        [out:json][timeout:5];
        node["highway"~"^(traffic_signals|stop|crossing)$"](\(bbox.south),\(bbox.west),\(bbox.north),\(bbox.east));
        out body;
        """
        var request = URLRequest(url: endpoint, timeoutInterval: timeoutSeconds)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = ("data=" + (query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query))
            .data(using: .utf8)

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return []
            }
            let rawNodes = Self.parseOverpassJSON(data)
            return Self.projectOntoRoute(rawNodes, routePoints: points)
        } catch {
            return []
        }
    }

    struct BoundingBox: Equatable, Sendable {
        let south: Double
        let west: Double
        let north: Double
        let east: Double
    }

    static func boundingBox(for points: [GeoCoordinate], padDegrees: Double) -> BoundingBox? {
        guard let first = points.first else { return nil }
        var minLat = first.latitude, maxLat = first.latitude
        var minLon = first.longitude, maxLon = first.longitude
        for p in points.dropFirst() {
            minLat = min(minLat, p.latitude)
            maxLat = max(maxLat, p.latitude)
            minLon = min(minLon, p.longitude)
            maxLon = max(maxLon, p.longitude)
        }
        return BoundingBox(
            south: minLat - padDegrees,
            west: minLon - padDegrees,
            north: maxLat + padDegrees,
            east: maxLon + padDegrees
        )
    }

    static func parseOverpassJSON(_ data: Data) -> [RawRoadControlNode] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let elements = root["elements"] as? [[String: Any]] else {
            return []
        }
        var out: [RawRoadControlNode] = []
        out.reserveCapacity(elements.count)
        for el in elements {
            guard (el["type"] as? String) == "node",
                  let lat = el["lat"] as? Double,
                  let lon = el["lon"] as? Double,
                  let tags = el["tags"] as? [String: Any],
                  let highway = tags["highway"] as? String,
                  let kind = RoadControlKind(rawValue: highway) else {
                continue
            }
            let idNum = (el["id"] as? NSNumber)?.stringValue ?? "\(lat),\(lon)"
            out.append(.init(id: "\(kind.rawValue):\(idNum)", kind: kind, coordinate: .init(latitude: lat, longitude: lon)))
        }
        return out
    }

    /// Projects raw OSM nodes onto the route polyline, discards nodes farther than `maxLateralMeters`,
    /// and deduplicates multiple poles belonging to the same intersection (`dedupeMeters`).
    static func projectOntoRoute(
        _ nodes: [RawRoadControlNode],
        routePoints: [GeoCoordinate],
        maxLateralMeters: Double = 18,
        dedupeMeters: Double = 22
    ) -> [RoadControlFeature] {
        guard routePoints.count >= 2, !nodes.isEmpty else { return [] }

        var cumulative = [Double](repeating: 0, count: routePoints.count)
        for i in 1..<routePoints.count {
            cumulative[i] = cumulative[i - 1] + routePoints[i - 1].distance(to: routePoints[i])
        }

        var candidates: [RoadControlFeature] = []
        for node in nodes {
            var bestLateral = Double.greatestFiniteMagnitude
            var bestAlong = 0.0
            for i in 0..<(routePoints.count - 1) {
                let a = routePoints[i]
                let b = routePoints[i + 1]
                let segLen = a.distance(to: b)
                guard segLen > 0 else { continue }
                let (t, lateral) = project(point: node.coordinate, onto: a, b)
                if lateral < bestLateral {
                    bestLateral = lateral
                    bestAlong = cumulative[i] + t * segLen
                }
            }
            if bestLateral <= maxLateralMeters {
                candidates.append(.init(
                    id: node.id,
                    kind: node.kind,
                    coordinate: node.coordinate,
                    distanceAlongRouteMeters: bestAlong
                ))
            }
        }

        candidates.sort { $0.distanceAlongRouteMeters < $1.distanceAlongRouteMeters }
        var deduped: [RoadControlFeature] = []
        for item in candidates {
            let duplicate = deduped.contains {
                $0.kind == item.kind && abs($0.distanceAlongRouteMeters - item.distanceAlongRouteMeters) <= dedupeMeters
            }
            if !duplicate {
                deduped.append(item)
            }
        }
        return deduped
    }

    private static func project(point p: GeoCoordinate, onto a: GeoCoordinate, _ b: GeoCoordinate) -> (t: Double, meters: Double) {
        let midLatRad = ((a.latitude + b.latitude) * 0.5) * .pi / 180
        let cosLat = max(0.01, cos(midLatRad))
        let ax = a.longitude * cosLat * 111_320
        let ay = a.latitude * 111_320
        let bx = b.longitude * cosLat * 111_320
        let by = b.latitude * 111_320
        let px = p.longitude * cosLat * 111_320
        let py = p.latitude * 111_320

        let dx = bx - ax
        let dy = by - ay
        let denom = dx * dx + dy * dy
        guard denom > 0 else { return (0, p.distance(to: a)) }
        let t = max(0, min(1, ((px - ax) * dx + (py - ay) * dy) / denom))
        let cx = ax + t * dx
        let cy = ay + t * dy
        return (t, hypot(px - cx, py - cy))
    }
}
