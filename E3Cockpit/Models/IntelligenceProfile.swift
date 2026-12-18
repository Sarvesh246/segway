import Foundation
import SwiftData

struct EnergyBaselines: Codable, Equatable, Sendable {
    var eco = Self.prior(for: .eco)
    var drive = Self.prior(for: .drive)
    var sport = Self.prior(for: .sport)

    subscript(mode: RideMode) -> ProvenancedValue<Double> {
        get {
            switch mode {
            case .eco: eco
            case .drive: drive
            case .sport: sport
            }
        }
        set {
            switch mode {
            case .eco: eco = newValue
            case .drive: drive = newValue
            case .sport: sport = newValue
            }
        }
    }

    mutating func reset(_ mode: RideMode) {
        self[mode] = Self.prior(for: mode)
    }

    private static func prior(for mode: RideMode) -> ProvenancedValue<Double> {
        let whPerMile: Double
        switch mode {
        case .eco: whPerMile = 11
        case .drive: whPerMile = 15
        case .sport: whPerMile = 21
        }
        return .estimated(whPerMile, confidence: 0, sampleCount: 0)
    }
}

struct CapacityObservation: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var recordedAt: Date
    var usableWh: ProvenancedValue<Double>
    var chargeCycles: ProvenancedValue<Int>
}

struct SeasonalEnergyBin: Codable, Equatable, Identifiable, Sendable {
    enum Season: String, Codable, Sendable {
        case winter, spring, summer, autumn
    }

    var id: UUID = UUID()
    var season: Season
    var rideMode: RideMode? = nil
    /// Bin bounds are lower-inclusive and upper-exclusive. Nil is unbounded.
    var minimumTemperatureCelsius: Double? = nil
    var maximumTemperatureCelsius: Double? = nil
    var minimumWindMPH: Double? = nil
    var maximumWindMPH: Double? = nil
    var whPerMile: ProvenancedValue<Double>
}

struct LearnedRoutine: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var name: String
    var templateID: UUID? = nil
    var weekdays: [TripWeekday]
    var timeZoneID: String
    var typicalDepartureMinuteOfDay: ProvenancedValue<Int>
}

/// Nil delegates to the planner's default for that preference.
struct TripTradeOffWeights: Codable, Equatable, Sendable {
    var travelTime: Double? = nil
    var energy: Double? = nil
    var walking: Double? = nil
    var preferredSegments: Double? = nil
}

/// Percent values use the 0...100 scale. Nil delegates to the reserve engine.
struct AdaptiveReserveParameters: Codable, Equatable, Sendable {
    var isEnabled: Bool? = nil
    var minimumSoCPercent: Double? = nil
    var maximumSoCPercent: Double? = nil
    var uncertaintyWeight: Double? = nil
}

struct ChargingWindow: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var weekdays: [TripWeekday]
    var timeZoneID: String
    var startMinuteOfDay: Int
    /// An end earlier than the start falls on the next local day.
    var endMinuteOfDay: Int
    var targetSoCPercent: Double? = nil
    var isEnabled: Bool = true
}

@Model
final class IntelligenceProfile {
    @Attribute(.unique) var id: UUID
    var energyBaselines: EnergyBaselines
    var usableCapacityWh: ProvenancedValue<Double>
    var capacityHistory: [CapacityObservation]
    var seasonalEnergyBins: [SeasonalEnergyBin]
    var prepOverhead: ProvenancedValue<TimeInterval>
    var exitOverhead: ProvenancedValue<TimeInterval>
    var routines: [LearnedRoutine]
    // SwiftData stores an all-nil composite as SQL NULL. Keep the persisted names for upgrades.
    var tradeOffWeights: TripTradeOffWeights?
    var adaptiveReserve: AdaptiveReserveParameters?

    var resolvedWeights: TripTradeOffWeights { tradeOffWeights ?? .init() }
    var resolvedReserve: AdaptiveReserveParameters { adaptiveReserve ?? .init() }
    var chargingWindows: [ChargingWindow]
    /// Outlier-gate variances must survive relaunches alongside the sample counts they belong to.
    var learningVarianceData: Data?

    var learningVariances: [String: Double] {
        get { learningVarianceData.flatMap { try? JSONDecoder().decode([String: Double].self, from: $0) } ?? [:] }
        set { learningVarianceData = try? JSONEncoder().encode(newValue) }
    }

    init(id: UUID = UUID()) {
        self.id = id
        self.energyBaselines = EnergyBaselines()
        self.usableCapacityWh = Self.defaultCapacity
        self.capacityHistory = []
        self.seasonalEnergyBins = []
        self.prepOverhead = Self.defaultPrepOverhead
        self.exitOverhead = Self.defaultExitOverhead
        self.routines = []
        self.tradeOffWeights = nil
        self.adaptiveReserve = nil
        self.chargingWindows = []
    }

    func resetBaseline(for mode: RideMode) {
        energyBaselines.reset(mode)
    }

    func resetUsableCapacity() {
        usableCapacityWh = Self.defaultCapacity
    }

    func resetPrepOverhead() {
        prepOverhead = Self.defaultPrepOverhead
    }

    func resetExitOverhead() {
        exitOverhead = Self.defaultExitOverhead
    }

    /// Replace an item in place or append it if its stable ID is new.
    func upsert<Item: Identifiable & Sendable>(
        _ item: Item, in collection: ReferenceWritableKeyPath<IntelligenceProfile, [Item]>
    ) {
        if let index = self[keyPath: collection].firstIndex(where: { $0.id == item.id }) {
            self[keyPath: collection][index] = item
        } else {
            self[keyPath: collection].append(item)
        }
    }

    func remove<Item: Identifiable & Sendable>(
        id: Item.ID, from collection: ReferenceWritableKeyPath<IntelligenceProfile, [Item]>
    ) {
        self[keyPath: collection].removeAll { $0.id == id }
    }

    private static var defaultCapacity: ProvenancedValue<Double> {
        .unavailable(reason: "Usable capacity not learned")
    }

    private static var defaultPrepOverhead: ProvenancedValue<TimeInterval> {
        .unavailable(reason: "Prep overhead not learned")
    }

    private static var defaultExitOverhead: ProvenancedValue<TimeInterval> {
        .unavailable(reason: "Exit overhead not learned")
    }
}
