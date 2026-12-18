import Foundation

extension TripEngine.Path {
    /// All cycling legs as one path, so conditions cover the whole trip.
    static func joining(_ legs: [TripEngine.Path]) -> Self {
        .init(points: legs.flatMap(\.points), steps: [],
              seconds: legs.reduce(0) { $0 + $1.seconds }, miles: legs.reduce(0) { $0 + $1.miles })
    }
}

/// Turns live weather and terrain into a multiplier on the flat Wh/mi baseline.
struct RouteConditions: Sendable {
    let weather: any WeatherProviding
    let elevation: any ElevationProviding

    static let shared = RouteConditions(
        weather: WeatherContextClient(googleAPIKey: MapsConfiguration.key ?? "", quotaGate: .shared),
        elevation: ElevationClient(googleAPIKey: MapsConfiguration.key ?? "", quotaGate: .shared)
    )

    /// Returns 1 whenever conditions can't be read, leaving the flat estimate in place.
    func factor(for path: TripEngine.Path, battery: TripEngine.Battery) async -> Double {
        guard let start = path.points.first, path.miles > 0,
              let mode = battery.mode.value, let rate = battery.rate.value, rate > 0,
              let window = try? await weather.weather(at: start),
              let stations = try? await elevation.profile(polyline: path.points) else { return 1 }
        let trace = RideTrace(
            stations: stations,
            meters: TripEngine.estimate(path.miles * EnergyPredictor.metersPerMile),
            bicycleSeconds: TripEngine.estimate(path.seconds),
            stopOffsetsMeters: [],
            departure: .now,
            returnDeparture: nil,
            weather: window,
            polyline: path.points
        )
        let inputs = EnergyInputs(
            mode: battery.mode,
            recovery: .estimated(.medium, confidence: 0, sampleCount: 0),
            massKg: .estimated(95, confidence: 0, sampleCount: 0),
            usableWh: battery.capacity,
            chargePercent: battery.charge,
            reservePercent: battery.reserve,
            rates: battery.rates
        )
        let report = EnergyPredictor().predict(trace, inputs: inputs)
        guard report.selected.value?.mode == mode, let wh = report.selected.value?.wh.value, wh > 0 else { return 1 }
        return min(2.0, max(0.7, wh / (path.miles * rate)))
    }
}
