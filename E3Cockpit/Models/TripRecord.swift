import Foundation
import SwiftData

struct TripMetrics: Codable, Equatable, Sendable {
    /// Arrival at the trip destination, including the walk from parking if recorded.
    var arrival: ProvenancedValue<Date>
    var energyWh: ProvenancedValue<Double>
    var arrivalSoCPercent: ProvenancedValue<Double>

    static func unavailable(reason: String) -> Self {
        Self(
            arrival: .unavailable(reason: reason),
            energyWh: .unavailable(reason: reason),
            arrivalSoCPercent: .unavailable(reason: reason)
        )
    }
}

struct RideWeather: Codable, Equatable, Sendable {
    var temperatureCelsius: ProvenancedValue<Double>
    var windSpeedMPH: ProvenancedValue<Double>
    /// Meteorological direction in degrees clockwise from true north.
    var windDirectionDegrees: ProvenancedValue<Double>
    var condition: ProvenancedValue<String>
}

struct TripContext: Codable, Equatable, Sendable {
    enum Purpose: String, Codable, Sendable {
        case commute, classTrip, errand, leisure, other
    }

    var purpose: Purpose? = nil
    var planID: UUID? = nil
    var templateID: UUID? = nil
    var datebookItemID: String? = nil
}

@Model
final class TripRecord {
    @Attribute(.unique) var id: UUID
    var rideStartedAt: Date
    var predicted: TripMetrics
    var actual: TripMetrics
    var distanceMiles: ProvenancedValue<Double>? = nil
    /// Hashed segment IDs in traversal order, including repeats.
    var hashedSegmentIDs: [String]
    var weather: RideWeather?
    var rideMode: ProvenancedValue<RideMode>
    private var contextData: Data
    var parkingSpotID: String?
    var lockDuration: ProvenancedValue<TimeInterval>
    var walkDuration: ProvenancedValue<TimeInterval>
    var visitedPlaceIDs: [String]

    var context: TripContext {
        get { (try? JSONDecoder().decode(TripContext.self, from: contextData)) ?? TripContext() }
        set { contextData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    init(
        id: UUID = UUID(), rideStartedAt: Date, predicted: TripMetrics, actual: TripMetrics,
        hashedSegmentIDs: [String] = [], weather: RideWeather? = nil,
        rideMode: ProvenancedValue<RideMode> = .unavailable(reason: "Mode not recorded"),
        context: TripContext = TripContext(), parkingSpotID: String? = nil,
        lockDuration: ProvenancedValue<TimeInterval> = .unavailable(reason: "Lock time not recorded"),
        walkDuration: ProvenancedValue<TimeInterval> = .unavailable(reason: "Walk time not recorded"),
        visitedPlaceIDs: [String] = []
    ) {
        self.id = id
        self.rideStartedAt = rideStartedAt
        self.predicted = predicted
        self.actual = actual
        self.hashedSegmentIDs = hashedSegmentIDs
        self.weather = weather
        self.rideMode = rideMode
        self.contextData = (try? JSONEncoder().encode(context)) ?? Data()
        self.parkingSpotID = parkingSpotID
        self.lockDuration = lockDuration
        self.walkDuration = walkDuration
        self.visitedPlaceIDs = visitedPlaceIDs
    }
}
