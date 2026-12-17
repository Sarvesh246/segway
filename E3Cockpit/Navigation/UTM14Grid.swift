import Foundation

/// WGS84 transverse Mercator, zone 14 North, in two-meter grid units.
enum UTM14Grid {
    struct Point {
        let x, y: Double
    }

    private static let a = 6_378_137.0
    private static let e2 = 0.0066943799901413165
    private static let ep2 = e2 / (1 - e2)
    private static let k = 0.9996
    private static let radians = Double.pi / 180
    private static let centralMeridian = -99.0
    private static let m0 = 1 - e2 / 4 - 3 * pow(e2, 2) / 64 - 5 * pow(e2, 3) / 256
    private static let m2 = 3 * e2 / 8 + 3 * pow(e2, 2) / 32 + 45 * pow(e2, 3) / 1024
    private static let m4 = 15 * pow(e2, 2) / 256 + 45 * pow(e2, 3) / 1024
    private static let m6 = 35 * pow(e2, 3) / 3072

    static func project(_ point: GeoCoordinate) throws -> Point {
        guard (0...84).contains(point.latitude), (-102 ... -96).contains(point.longitude) else {
            throw NavigationFailure.invalidInput
        }
        let phi = point.latitude * radians
        let delta = (point.longitude - centralMeridian) * radians * cos(phi)
        let n = a / sqrt(1 - e2 * pow(sin(phi), 2))
        let t = pow(tan(phi), 2)
        let c = ep2 * pow(cos(phi), 2)
        let meridian = a * (m0 * phi - m2 * sin(2 * phi) + m4 * sin(4 * phi) - m6 * sin(6 * phi))
        let east = delta + (1 - t + c) * pow(delta, 3) / 6
            + (5 - 18 * t + t * t + 72 * c - 58 * ep2) * pow(delta, 5) / 120
        let north = delta * delta / 2 + (5 - t + 9 * c + 4 * c * c) * pow(delta, 4) / 24
            + (61 - 58 * t + t * t + 600 * c - 330 * ep2) * pow(delta, 6) / 720
        return Point(x: (500_000 + k * n * east) / 2,
                     y: k * (meridian + n * tan(phi) * north) / 2)
    }

    static func coordinate(x: Int, y: Int) -> GeoCoordinate {
        let mu = Double(y) * 2 / (k * a * m0)
        let e1 = (1 - sqrt(1 - e2)) / (1 + sqrt(1 - e2))
        let phi = mu + (3 * e1 / 2 - 27 * pow(e1, 3) / 32) * sin(2 * mu)
            + (21 * e1 * e1 / 16 - 55 * pow(e1, 4) / 32) * sin(4 * mu)
            + 151 * pow(e1, 3) / 96 * sin(6 * mu) + 1097 * pow(e1, 4) / 512 * sin(8 * mu)
        let scale = 1 - e2 * pow(sin(phi), 2)
        let n = a / sqrt(scale)
        let r = a * (1 - e2) / pow(scale, 1.5)
        let t = pow(tan(phi), 2)
        let c = ep2 * pow(cos(phi), 2)
        let d = (Double(x) * 2 - 500_000) / (k * n)
        let latitude = d * d / 2 - (5 + 3 * t + 10 * c - 4 * c * c - 9 * ep2) * pow(d, 4) / 24
            + (61 + 90 * t + 298 * c + 45 * t * t - 252 * ep2 - 3 * c * c) * pow(d, 6) / 720
        let longitude = d - (1 + 2 * t + c) * pow(d, 3) / 6
            + (5 - 2 * c + 28 * t - 3 * c * c + 8 * ep2 + 24 * t * t) * pow(d, 5) / 120
        return GeoCoordinate(latitude: (phi - n * tan(phi) / r * latitude) / radians,
                             longitude: centralMeridian + longitude / (cos(phi) * radians))
    }
}
