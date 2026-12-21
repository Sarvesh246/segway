import Foundation

typealias P3<T: Sendable> = ProvenancedValue<T>

enum ContextSource: String, Codable, Sendable {
    case google, openMeteo, campusDEM
}

struct WeatherSample: Codable, Equatable, Sendable {
    let start, end, fetchedAt: Date
    let source: ContextSource
    let fahrenheit, windMPH, windFromDegrees: Double
    var precipitationProbability: Double? = nil
    var precipitationMM: Double? = nil
    var sunset: Date? = nil
}

struct WeatherWindow: Sendable {
    let current: P3<WeatherSample>
    let hourly: [P3<WeatherSample>]
}

protocol WeatherProviding: Sendable {
    func weather(at point: GeoCoordinate) async throws -> WeatherWindow
}

struct HeightSample: Codable, Equatable, Sendable {
    let meters: Double
    let source: ContextSource
    let fetchedAt: Date
}

struct Station: Sendable {
    let point: GeoCoordinate
    let alongMeters: Double
    let height: P3<HeightSample>
}

protocol ElevationProviding: Sendable {
    func profile(polyline: [GeoCoordinate]) async throws -> [Station]
}

enum RecoveryLevel: Sendable { case low, medium, high }

struct EnergyInputs: Sendable {
    let mode: P3<RideMode>
    let recovery: P3<RecoveryLevel>
    let massKg, usableWh, chargePercent, reservePercent: P3<Double>
    let rates: EnergyBaselines
}

protocol EnergyLearning: Sendable {
    func multiplier(from: GeoCoordinate, to: GeoCoordinate, mode: RideMode) -> P3<Double>
    func seasonalFactor(at date: Date, fahrenheit: Double, mode: RideMode) -> P3<Double>
    func usableCapacityWh(at date: Date) -> P3<Double>
}

extension EnergyLearning {
    func usableCapacityWh(at date: Date) -> P3<Double> {
        .unavailable(reason: "No learned usable capacity")
    }
}

struct RideTrace: Sendable {
    let stations: [Station]
    let meters, bicycleSeconds: P3<Double>
    let stopOffsetsMeters: [Double]
    let departure: Date
    let returnDeparture: Date?
    let weather: WeatherWindow
    var polyline: [GeoCoordinate] = []
}

struct GradeSpan: Sendable {
    let fromMeters, toMeters: Double
    let gradePercent: P3<Double>
    var points: [GeoCoordinate] = []
}

struct ModeCost: Sendable {
    let mode: RideMode
    let seconds, wh, batteryPoints, remainingPercent: P3<Double>
}

struct EnergyReport: Sendable {
    let selected: P3<ModeCost>
    let alternatives: [ModeCost]
    let coaching: P3<RideMode>
    let steep: P3<[GradeSpan]>
    var range: P3<EnergyRangeBands> = .unavailable(reason: "Range unavailable")
}

/// Route-equivalent miles available above reserve.
struct EnergyRangeBands: Sendable {
    let optimistic, realistic, conservative: Double
}

protocol EnergyPredicting: Sendable {
    func predict(_ trace: RideTrace, inputs: EnergyInputs, learning: (any EnergyLearning)?) -> EnergyReport
}

struct RackTarget: Sendable {
    let id: String
    let coordinate: GeoCoordinate
}

struct RouteQuery: Sendable {
    let origin, entrance: GeoCoordinate
    let rack: RackTarget
    let departure: Date
    let energy: EnergyInputs
}

enum PathKind: Sendable { case bicycle, walk }

struct RouteStep: Sendable {
    let instruction, maneuver: String?
    let meters, staticSeconds: P3<Double>
    let end: P3<GeoCoordinate>
}

struct RouteLeg: Sendable {
    let kind: PathKind
    let points: [GeoCoordinate]
    let steps: [RouteStep]
    let meters, seconds: P3<Double>
}

enum RouteRank: Hashable, Sendable { case fastest, shortest, mostEnergyEfficient }

struct RouteChoice: Sendable {
    let rack: RackTarget
    let access: RouteLeg
    let walk: RouteLeg?
    let energy: EnergyReport?
    let ranks: Set<RouteRank>
    let totalSeconds, totalMeters, deltaSeconds, deltaBatteryPoints: P3<Double>
}

protocol ScooterRouting: Sendable {
    func choices(for query: RouteQuery) async throws -> [RouteChoice]
}

enum NavigationFailure: Error, Equatable, Sendable {
    case invalidInput, missingKey, quota, offline, denied, malformed, noRoute

    var riderMessage: String {
        switch self {
        case .missingKey, .denied: "Check Google Places access in Settings or use Where to? for Apple Maps."
        case .quota: "Google’s request limit was reached. Try Where to? instead."
        case .offline: "Check your internet connection and try again."
        case .invalidInput, .noRoute: "Plan a route before searching for stops along it."
        case .malformed: "No usable results. Try another category."
        }
    }
}

struct NavigationHTTPResponse: Sendable {
    let data: Data
    let statusCode: Int
    let headers: [String: String]

    func header(_ name: String) -> String? {
        headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

typealias NavigationTransport = @Sendable (URLRequest) async throws -> NavigationHTTPResponse
typealias NavigationClock = @Sendable () -> Date
