import Foundation

func word(_ bytes: Data) -> UInt16 {
    UInt16(bytes[bytes.startIndex]) | (UInt16(bytes[bytes.startIndex + 1]) << 8)
}

enum E3Gear: UInt16, Sendable {
    case walk = 0, drive, sport, eco
}

extension RegisterKey where T == E3Gear {
    static var gear: Self {
        Self(metric: "ride_mode", expected: .init(board: 32, register: 0x75, length: 2)) {
            guard let gear = E3Gear(rawValue: word($0)) else { throw RegisterError.invalidValue }
            return gear
        }
    }
}

extension RegisterKey where T == RideMode {
    static var mode: Self {
        Self(metric: "ride_mode", expected: .init(board: 32, register: 0x75, length: 2)) {
            guard let mode = E3Gear(rawValue: word($0))?.riding else { throw RegisterError.invalidValue }
            return mode
        }
    }
}

extension E3Gear {
    var riding: RideMode? {
        switch self {
        case .walk: nil
        case .drive: .drive
        case .sport: .sport
        case .eco: .eco
        }
    }
}

extension RegisterKey where T == Double {
    static var speedMPH: Self {
        Self(metric: "speed", expected: .init(board: 32, register: 0xB5, length: 2)) {
            let tenths = abs(Int(Int16(bitPattern: word($0))))
            guard tenths <= 1000 else { throw RegisterError.invalidValue }
            return Double(tenths) / 16.09344
        }
    }

    static var voltage: Self {
        Self(metric: "voltage", expected: .init(board: 7, register: 0x8C, length: 2)) {
            let volts = Double(word($0)) / 100
            guard (15...50).contains(volts) else { throw RegisterError.invalidValue }
            return volts
        }
    }

    static var socPercent: Self {
        Self(metric: "soc", expected: .init(board: 32, register: 0xB4, length: 2)) {
            guard word($0) <= 100 else { throw RegisterError.invalidValue }
            return Double(word($0))
        }
    }

    static var odometerMiles: Self {
        Self(metric: "odometer", expected: .init(board: 32, register: 0xB7, length: 4)) {
            let meters = UInt32(word($0)) | (UInt32(word($0.dropFirst(2))) << 16)
            guard meters != UInt32.max else { throw RegisterError.invalidValue }
            return Double(meters) / 1609.344
        }
    }

    static var currentAmps: Self { Self(metric: "current") }
    static var powerWatts: Self { Self(metric: "power_watts") }
    static var batteryCelsius: Self {
        Self(metric: "battery_temp", expected: .init(board: 7, register: 0x96, length: 4)) {
            let s1 = Double(Int16(bitPattern: word($0)))
            let s2 = Double(Int16(bitPattern: word($0.dropFirst(2))))
            let avg = (s1 + s2) / 2
            guard (-40...100).contains(avg) else { throw RegisterError.invalidValue }
            return avg
        }
    }
    static var controllerCelsius: Self {
        Self(metric: "controller_temp", expected: .init(board: 32, register: 0x3E, length: 2)) {
            let celsius = Double(Int16(bitPattern: word($0))) / 10
            guard (-40...120).contains(celsius) else { throw RegisterError.invalidValue }
            return celsius
        }
    }
}

extension RegisterKey where T == Bool {
    static var ambientEnabled: Self {
        Self(metric: "ambient_enabled", expected: .init(board: 32, register: 0x8D, length: 2)) {
            let value = word($0)
            guard value == 0 || value == 1 else { throw RegisterError.invalidValue }
            return value == 1
        }
    }

    static var guardModeEnabled: Self {
        Self(metric: "guard_mode", expected: .init(board: 32, register: 0xB2, length: 2)) {
            (word($0) & 0x0002) != 0
        }
    }
}

extension RegisterKey where T == TailLightMode {
    static var tailLightMode: Self {
        Self(metric: "tail_light_mode", expected: .init(board: 32, register: 0x7A, length: 2)) {
            guard let mode = TailLightMode(rawValue: word($0)) else { throw RegisterError.invalidValue }
            return mode
        }
    }
}

extension RegisterKey where T == AmbientEffect {
    static var ambientEco: Self { ambientEffect(metric: "ambient_eco", register: 0x8A) }
    static var ambientDrive: Self { ambientEffect(metric: "ambient_drive", register: 0x8B) }
    static var ambientSport: Self { ambientEffect(metric: "ambient_sport", register: 0x8C) }

    private static func ambientEffect(metric: String, register: UInt8) -> Self {
        Self(metric: metric, expected: .init(board: 32, register: register, length: 2)) {
            guard let effect = AmbientEffect(rawValue: word($0)) else { throw RegisterError.invalidValue }
            return effect
        }
    }
}
