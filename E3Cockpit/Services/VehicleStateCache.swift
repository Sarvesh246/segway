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
}

enum VehicleStateCache {
    private static let keyPrefix = "e3.vehicle.cache."

    static func save(_ telemetry: ScooterTelemetry, serial: Data, at date: Date = .now) {
        let key = storageKey(for: serial)
        var cached = loadRaw(for: key) ?? CachedVehicleState(serialHash: key, savedAt: date)
        cached.savedAt = date
        if let v = telemetry.stateOfChargePercent.live { cached.socPercent = v }
        if let v = telemetry.batteryVoltage.live { cached.batteryVoltage = v }
        if let v = telemetry.isScooterAwake.live { cached.isScooterAwake = v }
        if let v = telemetry.isLocked.live { cached.isLocked = v }
        if let v = telemetry.rideMode.live {
            cached.rideModeRaw = switch v { case .drive: 1; case .sport: 2; case .eco: 3 }
        }
        if let v = telemetry.walkMode?.live { cached.walkMode = v }
        if let v = telemetry.ambient.enabled.live { cached.ambientEnabled = v }
        if let v = telemetry.ambient.eco.live { cached.ambientEcoRaw = v.rawValue }
        if let v = telemetry.ambient.drive.live { cached.ambientDriveRaw = v.rawValue }
        if let v = telemetry.ambient.sport.live { cached.ambientSportRaw = v.rawValue }
        if let v = telemetry.tailLightMode.live { cached.tailLightRaw = v.rawValue }
        if let v = telemetry.odometerMiles.live { cached.odometerMiles = v }
        if let data = try? JSONEncoder().encode(cached) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func restoreStaleTelemetry(for serial: Data) -> ScooterTelemetry? {
        guard let cached = loadRaw(for: storageKey(for: serial)) else { return nil }
        let at = cached.savedAt
        var t = ScooterTelemetry.unavailable(reason: "Last known")
        if let soc = cached.socPercent { t.stateOfChargePercent = .stale(soc, lastMeasured: at) }
        if let v = cached.batteryVoltage { t.batteryVoltage = .stale(v, lastMeasured: at) }
        if let awake = cached.isScooterAwake { t.isScooterAwake = .stale(awake, lastMeasured: at) }
        if let locked = cached.isLocked { t.isLocked = .stale(locked, lastMeasured: at) }
        if let raw = cached.rideModeRaw, let gear = E3Gear(rawValue: raw)?.riding {
            t.rideMode = .stale(gear, lastMeasured: at)
        }
        if let walk = cached.walkMode { t.walkMode = .stale(walk, lastMeasured: at) }
        if let on = cached.ambientEnabled { t.ambient.enabled = .stale(on, lastMeasured: at) }
        if let raw = cached.ambientEcoRaw, let eff = AmbientEffect(rawValue: raw) {
            t.ambient.eco = .stale(eff, lastMeasured: at)
        }
        if let raw = cached.ambientDriveRaw, let eff = AmbientEffect(rawValue: raw) {
            t.ambient.drive = .stale(eff, lastMeasured: at)
        }
        if let raw = cached.ambientSportRaw, let eff = AmbientEffect(rawValue: raw) {
            t.ambient.sport = .stale(eff, lastMeasured: at)
        }
        if let raw = cached.tailLightRaw, let tail = TailLightMode(rawValue: raw) {
            t.tailLightMode = .stale(tail, lastMeasured: at)
        }
        if let odo = cached.odometerMiles { t.odometerMiles = .stale(odo, lastMeasured: at) }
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
