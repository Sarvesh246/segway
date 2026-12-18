import Foundation

struct CachedVehicleState: Codable, Sendable, Equatable {
    var serialHash: String
    var savedAt: Date
    var socPercent: Double?
    var batteryVoltage: Double?
    var isScooterAwake: Bool?
    var isLocked: Bool?
    var rideModeRaw: UInt16?
    var walkMode: Bool?
    var ambientEnabled: Bool?
    var ambientEcoRaw: UInt16?
    var ambientDriveRaw: UInt16?
    var ambientSportRaw: UInt16?
    var tailLightRaw: UInt16?
    var odometerMiles: Double?
    /// When each field was last actually measured.
    var measuredAt: [String: Date]? = nil
}

enum VehicleStateCache {
    private static let keyPrefix = "e3.vehicle.cache."

    static func save(_ telemetry: ScooterTelemetry, serial: Data, at date: Date = .now) {
        let key = storageKey(for: serial)
        let existing = loadRaw(for: key)
        var cached = existing ?? CachedVehicleState(serialHash: key, savedAt: date)
        var stamps = cached.measuredAt ?? [:]
        func keep<V: Sendable>(_ reading: ProvenancedValue<V>, _ field: String, _ assign: (V) -> Void) {
            guard let value = reading.live, case .measured(let stamp) = reading.provenance else { return }
            assign(value)
            stamps[field] = stamp
        }
        keep(telemetry.stateOfChargePercent, "soc") { cached.socPercent = $0 }
        keep(telemetry.batteryVoltage, "volts") { cached.batteryVoltage = $0 }
        keep(telemetry.isScooterAwake, "awake") { cached.isScooterAwake = $0 }
        keep(telemetry.isLocked, "locked") { cached.isLocked = $0 }
        keep(telemetry.rideMode, "mode") { cached.rideModeRaw = switch $0 { case .drive: 1; case .sport: 2; case .eco: 3 } }
        if let walk = telemetry.walkMode { keep(walk, "walk") { cached.walkMode = $0 } }
        keep(telemetry.ambient.enabled, "ambient") { cached.ambientEnabled = $0 }
        keep(telemetry.ambient.eco, "eco") { cached.ambientEcoRaw = $0.rawValue }
        keep(telemetry.ambient.drive, "drive") { cached.ambientDriveRaw = $0.rawValue }
        keep(telemetry.ambient.sport, "sport") { cached.ambientSportRaw = $0.rawValue }
        keep(telemetry.tailLightMode, "tail") { cached.tailLightRaw = $0.rawValue }
        keep(telemetry.odometerMiles, "odometer") { cached.odometerMiles = $0 }
        // Speed polls arrive about once a second; only write when a value changed or 30 s passed.
        var comparable = cached
        comparable.measuredAt = existing?.measuredAt
        guard comparable != existing || date.timeIntervalSince(cached.savedAt) >= 30 else { return }
        cached.savedAt = date
        cached.measuredAt = stamps
        if let data = try? JSONEncoder().encode(cached) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func restoreStaleTelemetry(for serial: Data) -> ScooterTelemetry? {
        guard let cached = loadRaw(for: storageKey(for: serial)) else { return nil }
        func at(_ field: String) -> Date { cached.measuredAt?[field] ?? cached.savedAt }
        var t = ScooterTelemetry.unavailable(reason: "Last known")
        if let soc = cached.socPercent { t.stateOfChargePercent = .stale(soc, lastMeasured: at("soc")) }
        if let v = cached.batteryVoltage { t.batteryVoltage = .stale(v, lastMeasured: at("volts")) }
        if let awake = cached.isScooterAwake { t.isScooterAwake = .stale(awake, lastMeasured: at("awake")) }
        if let locked = cached.isLocked { t.isLocked = .stale(locked, lastMeasured: at("locked")) }
        if let raw = cached.rideModeRaw, let gear = E3Gear(rawValue: raw)?.riding {
            t.rideMode = .stale(gear, lastMeasured: at("mode"))
        }
        if let walk = cached.walkMode { t.walkMode = .stale(walk, lastMeasured: at("walk")) }
        if let on = cached.ambientEnabled { t.ambient.enabled = .stale(on, lastMeasured: at("ambient")) }
        if let raw = cached.ambientEcoRaw, let eff = AmbientEffect(rawValue: raw) {
            t.ambient.eco = .stale(eff, lastMeasured: at("eco"))
        }
        if let raw = cached.ambientDriveRaw, let eff = AmbientEffect(rawValue: raw) {
            t.ambient.drive = .stale(eff, lastMeasured: at("drive"))
        }
        if let raw = cached.ambientSportRaw, let eff = AmbientEffect(rawValue: raw) {
            t.ambient.sport = .stale(eff, lastMeasured: at("sport"))
        }
        if let raw = cached.tailLightRaw, let tail = TailLightMode(rawValue: raw) {
            t.tailLightMode = .stale(tail, lastMeasured: at("tail"))
        }
        if let odo = cached.odometerMiles { t.odometerMiles = .stale(odo, lastMeasured: at("odometer")) }
        return t
    }

    private static func loadRaw(for key: String) -> CachedVehicleState? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(CachedVehicleState.self, from: data)
    }

    private static func storageKey(for serial: Data) -> String {
        // Non-reversible FNV-1a 64-bit hash so raw serial never sits in UserDefaults keys.
        var hash: UInt64 = 14695981039346656037
        for byte in serial {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return keyPrefix + String(hash, radix: 16)
    }
}
