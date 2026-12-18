import Foundation
import SwiftData

struct StopNode: Codable, Equatable, Identifiable, Sendable {
    enum Timing: Codable, Equatable, Sendable {
        case fixedDeadline(Date)
        case flexibleErrand
    }

    var id: UUID
    var title: String
    var subtitle: String?
    var coordinate: GeoCoordinate
    var placeID: String?
    private var deadline: Date?
    /// User-supplied dwell duration in seconds.
    var dwellDuration: TimeInterval
    var preferredRackID: String?

    var timing: Timing {
        get { deadline.map(Timing.fixedDeadline) ?? .flexibleErrand }
        set {
            switch newValue {
            case .fixedDeadline(let date): deadline = date
            case .flexibleErrand: deadline = nil
            }
        }
    }

    init(
        id: UUID = UUID(), title: String, subtitle: String? = nil, coordinate: GeoCoordinate, placeID: String? = nil,
        timing: Timing = .flexibleErrand, dwellDuration: TimeInterval = 0, preferredRackID: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.coordinate = coordinate
        self.placeID = placeID
        self.dwellDuration = dwellDuration
        self.preferredRackID = preferredRackID
        self.timing = timing
    }
}

struct MultiStopPlan: Codable, Equatable, Identifiable, Sendable {
    struct Visit: Codable, Equatable, Identifiable, Sendable {
        var id: UUID { stop.id }
        var stop: StopNode
        /// Arrival is at the destination, including any walk after parking.
        var arrival: ProvenancedValue<Date>
        var departure: ProvenancedValue<Date>
        var remainingSoCPercent: ProvenancedValue<Double>
        var rackID: String? = nil
    }

    var id: UUID = UUID()
    var origin: GeoCoordinate
    var visits: [Visit]
    var departure: ProvenancedValue<Date>
    var totalEnergyWh: ProvenancedValue<Double>
}

@Model
final class TripTemplate {
    @Attribute(.unique) var id: UUID
    var name: String
    var origin: GeoCoordinate?
    var stops: [StopNode]
    var preferredRideMode: RideMode?
    var isPreferred: Bool = false

    init(
        id: UUID = UUID(), name: String, stops: [StopNode],
        origin: GeoCoordinate? = nil, preferredRideMode: RideMode? = nil
    ) {
        self.id = id
        self.name = name
        self.stops = stops
        self.origin = origin
        self.preferredRideMode = preferredRideMode
    }
}

struct FeasibilityResult: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case feasible, infeasible, undetermined
    }

    enum Constraint: Codable, Equatable, Sendable {
        case deadline(stopID: UUID)
        case reserve
        case route(stopID: UUID)
    }

    var status: Status
    var affectedConstraints: [Constraint] = []
    var minimumSoCPercent: ProvenancedValue<Double>
    var relaxationProposals: [RelaxationProposal] = []
}

struct RelaxationProposal: Codable, Equatable, Identifiable, Sendable {
    enum Change: Codable, Equatable, Sendable {
        case shiftDeadline(stopID: UUID, suggestedDeadline: ProvenancedValue<Date>)
        case removeFlexibleStop(stopID: UUID)
        case changeRideMode(RideMode)
        case departEarlier(ProvenancedValue<Date>)
        case chargeBeforeDeparture(targetSoCPercent: ProvenancedValue<Double>)
    }

    var id: UUID = UUID()
    var change: Change
    var reason: String
    var revisedPlan: MultiStopPlan? = nil
}

struct ReachabilityEnvelope: Codable, Equatable, Sendable {
    var origin: GeoCoordinate
    var boundary: ProvenancedValue<[GeoCoordinate]>
    var maximumDistanceMiles: ProvenancedValue<Double>
    var energyBudgetWh: ProvenancedValue<Double>
    var reserveSoCPercent: ProvenancedValue<Double>
}

struct DetourCandidate: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var stop: StopNode
    var proposedPlan: MultiStopPlan
    var addedDuration: ProvenancedValue<TimeInterval>
    var addedEnergyWh: ProvenancedValue<Double>
    var feasibility: FeasibilityResult
}
