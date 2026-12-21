import Foundation

struct MaintenanceLog: Codable, Equatable, Sendable {
    var lastTirePumpAt: Date? = nil
    var lastTirePumpMiles: Double? = nil
    var lastTirePSI: Double? = nil
    var lastBrakeCheckAt: Date? = nil
    var lastBrakeCheckMiles: Double? = nil
}

struct MaintenanceItemStatus: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case tirePressure = "Tire pressure check"
        case brakeAndStem = "Brake & stem-bolt inspection"
    }

    let id: String
    let kind: Kind
    let isDue: Bool
    let milesSinceLast: Double
    let milesLimit: Double
    let daysSinceLast: Int?
    let daysLimit: Int?
    let summary: String
}

struct TireEfficiencyDelta: Equatable, Sendable {
    /// Positive means fewer Wh/mi (more efficient) since pumping tires.
    let savedWhPerMile: Double
    let beforeWhPerMile: Double
    let afterWhPerMile: Double
    let afterRideCount: Int

    var headline: String {
        let sign = savedWhPerMile >= 0 ? "+" : ""
        return "Efficiency changed by \(sign)\(String(format: "%.1f", savedWhPerMile)) Wh/mi since your last tire fill"
    }
}

struct MaintenanceSummary: Equatable, Sendable {
    let totalTrackedMiles: Double
    let items: [MaintenanceItemStatus]
    let efficiencyDelta: TireEfficiencyDelta?

    var hasDueItem: Bool { items.contains(where: \.isDue) }
}

enum MaintenanceTracker {
    static let storageKey = "maintenance.log.v1"
    static let tireIntervalMiles: Double = 100
    static let tireIntervalDays: Int = 14
    static let brakeIntervalMiles: Double = 300

    static func load(defaults: UserDefaults = .standard) -> MaintenanceLog {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(MaintenanceLog.self, from: data) else {
            return MaintenanceLog()
        }
        return decoded
    }

    static func save(_ log: MaintenanceLog, defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(log) {
            defaults.set(data, forKey: storageKey)
        }
    }

    @discardableResult
    static func logTirePump(
        currentMiles: Double,
        psi: Double? = nil,
        at date: Date = .now,
        defaults: UserDefaults = .standard
    ) -> MaintenanceLog {
        var log = load(defaults: defaults)
        log.lastTirePumpAt = date
        log.lastTirePumpMiles = currentMiles
        log.lastTirePSI = psi
        save(log, defaults: defaults)
        return log
    }

    @discardableResult
    static func logBrakeInspection(
        currentMiles: Double,
        at date: Date = .now,
        defaults: UserDefaults = .standard
    ) -> MaintenanceLog {
        var log = load(defaults: defaults)
        log.lastBrakeCheckAt = date
        log.lastBrakeCheckMiles = currentMiles
        save(log, defaults: defaults)
        return log
    }

    static func summarize(
        odometerMiles: Double?,
        records: [TripRecord],
        log: MaintenanceLog,
        now: Date = .now
    ) -> MaintenanceSummary {
        let tripMiles = records.reduce(0.0) { $0 + max(0, $1.distanceMiles?.value ?? 0) }
        let totalMiles = max(odometerMiles ?? 0, tripMiles)

        let tireMiles = max(0, totalMiles - (log.lastTirePumpMiles ?? 0))
        let tireDays = log.lastTirePumpAt.map { max(0, Int(now.timeIntervalSince($0) / 86_400)) }
        let tireDue = tireMiles >= tireIntervalMiles || (tireDays ?? 0) >= tireIntervalDays
        let tireSummary: String = {
            if let lastAt = log.lastTirePumpAt {
                let days = tireDays ?? 0
                let psiNote = log.lastTirePSI.map { " · \(Int($0.rounded())) PSI" } ?? ""
                return "\(String(format: "%.0f", tireMiles)) mi · \(days)d since \(lastAt.formatted(date: .abbreviated, time: .omitted))\(psiNote)"
            }
            return "\(String(format: "%.0f", tireMiles)) / \(Int(tireIntervalMiles)) mi tracked"
        }()

        let brakeMiles = max(0, totalMiles - (log.lastBrakeCheckMiles ?? 0))
        let brakeDue = brakeMiles >= brakeIntervalMiles
        let brakeSummary: String = {
            if let lastAt = log.lastBrakeCheckAt {
                return "\(String(format: "%.0f", brakeMiles)) / \(Int(brakeIntervalMiles)) mi since \(lastAt.formatted(date: .abbreviated, time: .omitted))"
            }
            return "\(String(format: "%.0f", brakeMiles)) / \(Int(brakeIntervalMiles)) mi tracked"
        }()

        let items = [
            MaintenanceItemStatus(
                id: "tires",
                kind: .tirePressure,
                isDue: tireDue,
                milesSinceLast: tireMiles,
                milesLimit: tireIntervalMiles,
                daysSinceLast: tireDays,
                daysLimit: tireIntervalDays,
                summary: tireSummary
            ),
            MaintenanceItemStatus(
                id: "brakes",
                kind: .brakeAndStem,
                isDue: brakeDue,
                milesSinceLast: brakeMiles,
                milesLimit: brakeIntervalMiles,
                daysSinceLast: log.lastBrakeCheckAt.map { max(0, Int(now.timeIntervalSince($0) / 86_400)) },
                daysLimit: nil,
                summary: brakeSummary
            )
        ]

        let delta = computeTireEfficiencyDelta(records: records, pumpDate: log.lastTirePumpAt)
        return MaintenanceSummary(totalTrackedMiles: totalMiles, items: items, efficiencyDelta: delta)
    }

    static func computeTireEfficiencyDelta(records: [TripRecord], pumpDate: Date?) -> TireEfficiencyDelta? {
        guard let pumpDate else { return nil }
        let valid: [(date: Date, whPerMile: Double)] = records.compactMap { record in
            guard let wh = record.actual.energyWh.value,
                  let miles = record.distanceMiles?.value,
                  miles >= 0.25, wh > 0 else { return nil }
            let rate = wh / miles
            guard rate.isFinite, (4...80).contains(rate) else { return nil }
            return (record.rideStartedAt, rate)
        }
        let before = valid.filter { $0.date < pumpDate }.prefix(10)
        let after = valid.filter { $0.date >= pumpDate }.prefix(10)
        guard !before.isEmpty, !after.isEmpty else { return nil }
        let beforeAvg = before.reduce(0.0) { $0 + $1.whPerMile } / Double(before.count)
        let afterAvg = after.reduce(0.0) { $0 + $1.whPerMile } / Double(after.count)
        return TireEfficiencyDelta(
            savedWhPerMile: beforeAvg - afterAvg,
            beforeWhPerMile: beforeAvg,
            afterWhPerMile: afterAvg,
            afterRideCount: after.count
        )
    }
}
