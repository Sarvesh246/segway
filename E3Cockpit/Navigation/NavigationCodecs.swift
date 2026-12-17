import Foundation

enum SpatialGrid {
    static let earthRadiusMeters = 6_371_008.8

    struct Key: Hashable, Codable, Sendable {
        let row: Int
        let column: Int
    }

    static func key(for point: GeoCoordinate, cellMeters s: Double) -> Key {
        let lat = min(90.0, max(-90.0, point.latitude))
        let lon = wrapLongitude(point.longitude)
        let rad = Double.pi / 180.0
        let meridionalArc = earthRadiusMeters * (lat + 90.0) * rad
        let row = Int(floor(meridionalArc / s))
        let midLatRad = ((Double(row) + 0.5) * s / earthRadiusMeters) - (Double.pi / 2.0)
        let cosMid = max(1e-6, cos(midLatRad))
        let eastArc = earthRadiusMeters * cosMid * (lon + 180.0) * rad
        let col = Int(floor(eastArc / s))
        return Key(row: row, column: col)
    }

    static func center(for key: Key, cellMeters s: Double) -> GeoCoordinate {
        let deg = 180.0 / Double.pi
        let midLatRad = ((Double(key.row) + 0.5) * s / earthRadiusMeters) - (Double.pi / 2.0)
        let lat = min(90.0, max(-90.0, midLatRad * deg))
        let cosMid = max(1e-6, cos(midLatRad))
        let lonRad = ((Double(key.column) + 0.5) * s) / (earthRadiusMeters * cosMid) - Double.pi
        let lon = wrapLongitude(lonRad * deg)
        return GeoCoordinate(latitude: lat, longitude: lon)
    }

    private static func wrapLongitude(_ lon: Double) -> Double {
        var x = (lon + 180.0).truncatingRemainder(dividingBy: 360.0)
        if x < 0 { x += 360.0 }
        return x - 180.0
    }
}

enum PolylineCodec {
    static func decode(_ encoded: String) -> [GeoCoordinate]? {
        guard !encoded.isEmpty else { return nil }
        let bytes = Array(encoded.utf8)
        var index = 0
        var lat = 0
        var lon = 0
        var points: [GeoCoordinate] = []

        while index < bytes.count {
            guard let dLat = nextDelta(bytes, &index), let dLon = nextDelta(bytes, &index) else { return nil }
            lat += dLat
            lon += dLon
            let coord = GeoCoordinate(latitude: Double(lat) / 1e5, longitude: Double(lon) / 1e5)
            guard coord.isValid else { return nil }
            points.append(coord)
        }
        return points.count >= 2 ? points : nil
    }

    private static func nextDelta(_ bytes: [UInt8], _ index: inout Int) -> Int? {
        var result = 0
        var shift = 0
        while index < bytes.count {
            let b = Int(bytes[index]) - 63
            index += 1
            guard (0...63).contains(b) else { return nil }
            result |= (b & 0x1F) << shift
            shift += 5
            if shift > 35 { return nil }
            if b < 0x20 {
                return (result & 1) != 0 ? ~(result >> 1) : (result >> 1)
            }
        }
        return nil
    }

    static func sample75m(polyline: [GeoCoordinate]) -> (samples: [(point: GeoCoordinate, alongMeters: Double)], totalMeters: Double)? {
        var deduped: [GeoCoordinate] = []
        for p in polyline {
            guard p.isValid else { return nil }
            if deduped.last != p { deduped.append(p) }
        }
        guard deduped.count >= 2 else { return nil }

        var cum: [Double] = [0]
        cum.reserveCapacity(deduped.count)
        for i in 1..<deduped.count {
            cum.append(cum[i - 1] + deduped[i - 1].distance(to: deduped[i]))
        }
        guard let total = cum.last, total.isFinite, total > 0 else { return nil }

        let n = min(149, Int(ceil(total / 75.0)))
        var result: [(GeoCoordinate, Double)] = []
        result.reserveCapacity(n + 1)
        var edge = 0
        for i in 0...n {
            let target = (Double(i) * total) / Double(n)
            if i == n {
                result.append((deduped.last!, total))
                break
            }
            while edge + 1 < cum.count - 1 && cum[edge + 1] < target { edge += 1 }
            let segStart = cum[edge]
            let segLen = cum[edge + 1] - segStart
            let f = segLen > 0 ? min(1, max(0, (target - segStart) / segLen)) : 0
            let pt = interpolateGreatCircle(from: deduped[edge], to: deduped[edge + 1], fraction: f)
            result.append((pt, target))
        }
        return (result, total)
    }

    static func interpolateGreatCircle(from a: GeoCoordinate, to b: GeoCoordinate, fraction f: Double) -> GeoCoordinate {
        if f <= 0 { return a }
        if f >= 1 { return b }
        let rad = Double.pi / 180.0
        let lat1 = a.latitude * rad, lon1 = a.longitude * rad
        let lat2 = b.latitude * rad, lon2 = b.longitude * rad
        let d = 2 * asin(sqrt(min(1, max(0, pow(sin((lat2 - lat1) / 2), 2)
            + cos(lat1) * cos(lat2) * pow(sin((lon2 - lon1) / 2), 2)))))
        if d < 1e-12 { return a }
        let sinD = sin(d)
        let w1 = sin((1 - f) * d) / sinD
        let w2 = sin(f * d) / sinD
        let x = w1 * cos(lat1) * cos(lon1) + w2 * cos(lat2) * cos(lon2)
        let y = w1 * cos(lat1) * sin(lon1) + w2 * cos(lat2) * sin(lon2)
        let z = w1 * sin(lat1) + w2 * sin(lat2)
        let lat = atan2(z, sqrt(x * x + y * y)) / rad
        let lon = atan2(y, x) / rad
        return GeoCoordinate(latitude: lat, longitude: lon)
    }
}

enum POSIXFormatting {
    static func decimal(_ value: Double, places: Int = 6) -> String {
        String(format: "%.\(places)f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    static func parseRFC3339UTC(_ raw: String) -> Date? {
        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f1.date(from: raw) { return d }
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        return f2.date(from: raw)
    }

    static func parseProtobufDuration(_ raw: String) -> Double? {
        guard raw.hasSuffix("s"), let val = Double(raw.dropLast()), val.isFinite, val > 0 else { return nil }
        return val
    }
}
