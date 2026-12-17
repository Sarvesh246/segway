import Foundation

enum RideMode: String, Codable, CaseIterable, Sendable {
    case eco, drive, sport
}

struct RGBUnderglow: Codable, Equatable, Sendable {
    var red: UInt8
    var green: UInt8
    var blue: UInt8
}

struct ScooterTelemetry: Codable, Equatable, Sendable {
    var speedMPH: ProvenancedValue<Double>
    var batteryVoltage: ProvenancedValue<Double>
    /// The telemetry source defines the sign convention for current and power.
    var batteryCurrentAmps: ProvenancedValue<Double>
    var powerWatts: ProvenancedValue<Double>
    var stateOfChargePercent: ProvenancedValue<Double>
    var controllerTemperatureCelsius: ProvenancedValue<Double>
    var batteryTemperatureCelsius: ProvenancedValue<Double>
    var rideMode: ProvenancedValue<RideMode>
    var walkMode: ProvenancedValue<Bool>? = nil
    var modeLabel: ProvenancedValue<String> {
        if let walkMode, walkMode.value == true { return walkMode.map { _ in "Walk" } }
        return rideMode.map { $0.rawValue.capitalized }
    }
    var isLocked: ProvenancedValue<Bool>
    var isHeadlightOn: ProvenancedValue<Bool>
    var underglow: ProvenancedValue<RGBUnderglow>
    var odometerMiles: ProvenancedValue<Double>
    var chargeCycles: ProvenancedValue<Int>
    /// Values are in volts and ordered by BMS cell-group index.
    var cellGroupVoltages: ProvenancedValue<[Double]>

    static func unavailable(reason: String) -> Self {
        Self(
            speedMPH: .unavailable(reason: reason),
            batteryVoltage: .unavailable(reason: reason),
            batteryCurrentAmps: .unavailable(reason: reason),
            powerWatts: .unavailable(reason: reason),
            stateOfChargePercent: .unavailable(reason: reason),
            controllerTemperatureCelsius: .unavailable(reason: reason),
            batteryTemperatureCelsius: .unavailable(reason: reason),
            rideMode: .unavailable(reason: reason),
            isLocked: .unavailable(reason: reason),
            isHeadlightOn: .unavailable(reason: reason),
            underglow: .unavailable(reason: reason),
            odometerMiles: .unavailable(reason: reason),
            chargeCycles: .unavailable(reason: reason),
            cellGroupVoltages: .unavailable(reason: reason)
        )
    }
}
