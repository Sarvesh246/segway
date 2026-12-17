import XCTest
@testable import E3Cockpit

final class EnergyPredictorTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    func testRoundTripWindClimbColdStopsAndMeasuredRegen() throws {
        let trace = trace(heights: [0, 30, 42], wind: 10, cold: 45, returning: true, stops: [100, 100])
        let report = EnergyPredictor().predict(trace, inputs: inputs(mode: .eco))
        let cost = try XCTUnwrap(report.selected.value)
        // Eco at 10 mph: +10 mph headwind gives 1.375, -10 mph gives 0.875.
        let flat = 11 * (1.375 + 0.875) * (0.5 + 0.5 * 1.05)
        let gravityWh = 100.0 * 9.80665 * 42 / 3_600
        let expected = (flat + gravityWh / 0.78) * 1.10 - gravityWh * 0.20
        XCTAssertEqual(try XCTUnwrap(cost.wh.value), expected, accuracy: 1e-9)
        XCTAssertEqual(cost.seconds.value, 720)
        let grades = try XCTUnwrap(report.steep.value)
        XCTAssertEqual(grades.compactMap { $0.gradePercent.value }, [30, -30])
        XCTAssertEqual(grades.map(\.fromMeters), [0, 300])
        let unverified = EnergyPredictor().predict(trace, inputs: inputs(mode: .eco, verified: false))
        XCTAssertEqual(try XCTUnwrap(unverified.selected.value?.wh.value), expected + gravityWh * 0.20, accuracy: 1e-9)
    }

    func testWindFromBearingAndReturnForecast() throws {
        let north = GeoCoordinate(latitude: 1, longitude: 0)
        let east = GeoCoordinate(latitude: 0, longitude: 1)
        let origin = GeoCoordinate(latitude: 0, longitude: 0)
        let weather = sample(start: now, duration: 3_600, wind: 10, cold: 55)
        XCTAssertEqual(EnergySegment.headwindMPH(weather, from: origin, to: north), 10, accuracy: 1e-9)
        XCTAssertEqual(EnergySegment.headwindMPH(weather, from: origin, to: east), 0, accuracy: 1e-9)
        XCTAssertEqual(EnergySegment.headwindMPH(weather, from: north, to: origin), -10, accuracy: 1e-9)
        let trip = trace(heights: [0, 0], wind: 0, cold: 55, returning: true)
        let later = sample(start: now.addingTimeInterval(3_600), duration: 3_600, wind: 0, cold: 45)
        let changed = RideTrace(stations: trip.stations, meters: trip.meters, bicycleSeconds: trip.bicycleSeconds,
                                stopOffsetsMeters: [], departure: now, returnDeparture: later.start,
                                weather: .init(current: trip.weather.current, hourly: [prior(later)]))
        let result = EnergyPredictor().predict(changed, inputs: inputs(mode: .eco))
        XCTAssertEqual(try XCTUnwrap(result.selected.value?.wh.value), 11 + 12.1, accuracy: 1e-9)
    }

    func testReserveCoachingUsesFullTripAndRangeBands() throws {
        let trace = trace(heights: [0, 0], returning: true)
        let result = EnergyPredictor().predict(trace, inputs: inputs(mode: .sport, charge: 25))
        XCTAssertEqual(result.coaching.value, .drive)
        XCTAssertEqual(result.alternatives.map(\.mode), [.drive, .eco])
        let bands = try XCTUnwrap(result.range.value)
        XCTAssertEqual(bands.realistic, 34.0 / 21.0, accuracy: 1e-9)
        XCTAssertLessThan(bands.conservative, bands.realistic)
        XCTAssertGreaterThan(bands.optimistic, bands.realistic)
        let eco = EnergyPredictor().predict(trace, inputs: inputs(mode: .sport, charge: 22))
        XCTAssertEqual(eco.coaching.value, .eco)
        let neither = EnergyPredictor().predict(trace, inputs: inputs(mode: .sport, charge: 21))
        XCTAssertNil(neither.coaching.value)
    }

    func testLearnedInputsReplacePriorsAndStalenessPreventsCoaching() throws {
        let trace = trace(heights: [0, 0], cold: 45)
        let result = EnergyPredictor().predict(trace, inputs: inputs(mode: .eco), learning: Calibration())
        let selected = try XCTUnwrap(result.selected.value)
        XCTAssertEqual(try XCTUnwrap(selected.wh.value), 11 * 2 * 1.2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(selected.batteryPoints.value), 13.2, accuracy: 1e-9)
        XCTAssertEqual(selected.wh.provenance, .estimated(confidence: 0.7, sampleCount: 20))

        let older = now.addingTimeInterval(-1_000)
        let stale = EnergyPredictor().predict(trace, inputs: inputs(mode: .sport, charge: 20),
                                              learning: Calibration(stale: older))
        XCTAssertEqual(stale.selected.value?.wh.provenance, .stale(lastMeasured: older))
        XCTAssertNil(stale.coaching.value)
    }

    func testMissingInputsKeepIndependentMetrics() throws {
        let trace = trace(heights: [0, nil])
        let result = EnergyPredictor().predict(trace, inputs: inputs(mode: .eco))
        XCTAssertEqual(result.selected.value?.seconds.value, 360)
        XCTAssertNil(result.selected.value?.wh.value)
        XCTAssertNil(result.range.value)
        XCTAssertNil(result.steep.value)
        let flat = self.trace(heights: [0, 0])
        let missingCharge = EnergyPredictor().predict(flat, inputs: inputs(mode: .eco, charge: nil))
        XCTAssertEqual(missingCharge.selected.value?.wh.value, 11)
        XCTAssertNil(missingCharge.selected.value?.remainingPercent.value)
    }

    private func trace(heights: [Double?], wind: Double = 0, cold: Double = 55,
                       returning: Bool = false, stops: [Double] = []) -> RideTrace {
        let stations = heights.enumerated().map { i, height in
            Station(point: GeoCoordinate(latitude: Double(i) * 0.001, longitude: 0), alongMeters: Double(i) * 100,
                    height: height.map { prior(HeightSample(meters: $0, source: .campusDEM, fetchedAt: now)) }
                        ?? .unavailable(reason: "Missing test height"))
        }
        return RideTrace(stations: stations, meters: prior(1_609.344), bicycleSeconds: prior(100),
                         stopOffsetsMeters: stops, departure: now,
                         returnDeparture: returning ? now.addingTimeInterval(900) : nil,
                         weather: .init(current: prior(sample(start: now, duration: 3_600, wind: wind, cold: cold)), hourly: []))
    }

    private func sample(start: Date, duration: Double, wind: Double, cold: Double) -> WeatherSample {
        WeatherSample(start: start, end: start.addingTimeInterval(duration), fetchedAt: now, source: .google,
                      fahrenheit: cold, windMPH: wind, windFromDegrees: 0)
    }

    private func inputs(mode: RideMode, charge: Double? = 80, verified: Bool = true) -> EnergyInputs {
        EnergyInputs(mode: .measured(mode, at: now), recovery: verified ? .measured(.high, at: now) : prior(.high),
                     massKg: prior(100), usableWh: .unavailable(reason: "Use capacity prior"),
                     chargePercent: charge.map { .measured($0, at: now) } ?? .unavailable(reason: "No charge"),
                     reservePercent: prior(15), rates: EnergyBaselines())
    }

    private func prior<T: Sendable>(_ value: T) -> P3<T> {
        .estimated(value, confidence: 0, sampleCount: 0)
    }
}

private struct Calibration: EnergyLearning {
    var stale: Date?
    func multiplier(from: GeoCoordinate, to: GeoCoordinate, mode: RideMode) -> P3<Double> {
        if let stale { return .stale(2, lastMeasured: stale) }
        return .estimated(2, confidence: 0.8, sampleCount: 30)
    }
    func seasonalFactor(at date: Date, fahrenheit: Double, mode: RideMode) -> P3<Double> {
        .estimated(1.2, confidence: 0.7, sampleCount: 20)
    }
    func usableCapacityWh(at date: Date) -> P3<Double> { .estimated(200, confidence: 0.9, sampleCount: 40) }
}
