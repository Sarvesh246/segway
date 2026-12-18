import Foundation

enum RideMode: String, Codable, CaseIterable, Sendable {
    case eco, drive, sport
}

struct RGBUnderglow: Codable, Equatable, Sendable {
    var red: UInt8
    var green: UInt8
    var blue: UInt8
}

enum AmbientEffect: UInt16, Codable, CaseIterable, Sendable {
    case breathing = 1
    case flowing = 2
    case rainbow = 3

    var label: String {
        switch self {
        case .breathing: "Breathing"
        case .flowing: "Flowing"
        case .rainbow: "Rainbow"
        }
    }
}

enum TailLightMode: UInt16, Codable, CaseIterable, Sendable {
    case flashing = 0
    case alwaysOn = 1

    var label: String {
        switch self {
        case .flashing: "Flashing"
        case .alwaysOn: "Always On"
        }
    }
}

struct AmbientLighting: Codable, Equatable, Sendable {
    var enabled: ProvenancedValue<Bool>
    var eco: ProvenancedValue<AmbientEffect>
    var drive: ProvenancedValue<AmbientEffect>
    var sport: ProvenancedValue<AmbientEffect>

    static func unavailable(reason: String) -> Self {
        Self(
            enabled: .unavailable(reason: reason),
            eco: .unavailable(reason: reason),
            drive: .unavailable(reason: reason),
            sport: .unavailable(reason: reason)
        )
    }

    func effect(for mode: RideMode) -> ProvenancedValue<AmbientEffect> {
        switch mode {
        case .eco: eco
        case .drive: drive
        case .sport: sport
        }
    }

    mutating func setEffect(_ value: ProvenancedValue<AmbientEffect>, for mode: RideMode) {
        switch mode {
        case .eco: eco = value
        case .drive: drive = value
        case .sport: sport = value
        }
    }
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
        // An old Walk reading must not hide a live Eco, Drive or Sport reading.
        if let walkMode, walkMode.value == true, walkMode.live == true || rideMode.live == nil {
            return walkMode.map { _ in "Walk" }
        }
        return rideMode.map { $0.rawValue.capitalized }
    }
    var isLocked: ProvenancedValue<Bool>
    var isScooterAwake: ProvenancedValue<Bool> = .unavailable(reason: "Unavailable")
    var guardModeEnabled: ProvenancedValue<Bool> = .unavailable(reason: "Unavailable")
    var isHeadlightOn: ProvenancedValue<Bool>
    var tailLightMode: ProvenancedValue<TailLightMode> = .unavailable(reason: "Unavailable")
    var underglow: ProvenancedValue<RGBUnderglow>
    var ambient: AmbientLighting = .unavailable(reason: "Unavailable")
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
            isScooterAwake: .unavailable(reason: reason),
            guardModeEnabled: .unavailable(reason: reason),
            isHeadlightOn: .unavailable(reason: reason),
            tailLightMode: .unavailable(reason: reason),
            underglow: .unavailable(reason: reason),
            ambient: .unavailable(reason: reason),
            odometerMiles: .unavailable(reason: reason),
            chargeCycles: .unavailable(reason: reason),
            cellGroupVoltages: .unavailable(reason: reason)
        )
    }
}
