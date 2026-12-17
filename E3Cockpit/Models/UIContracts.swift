import Foundation
import Observation

struct ParkedCardItem: Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var coordinate: GeoCoordinate
    var source: ParkingSource
    var parkedAt: ProvenancedValue<Date>
    var isLocked: ProvenancedValue<Bool>
    var walkDuration: ProvenancedValue<TimeInterval>
    var localPhotoFilename: String? = nil
    var zoneRule: ParkingZoneRule = .unknown
}

struct CopilotMessage: Equatable, Identifiable, Sendable {
    enum Role: String, Sendable {
        case rider, assistant
    }

    var id: UUID = UUID()
    var role: Role
    var text: String
    var createdAt: Date
    var itinerary: ProposedItineraryCard? = nil
}

struct ProposedItineraryCard: Equatable, Identifiable, Sendable {
    var id: UUID { plan.id }
    var title: String
    var plan: MultiStopPlan
    var feasibility: FeasibilityResult
}

struct AccuracySnapshot: Equatable, Sendable {
    var arrivalMeanAbsoluteError: ProvenancedValue<TimeInterval>
    var energyMeanAbsoluteErrorWh: ProvenancedValue<Double>
    var arrivalSoCMeanAbsoluteErrorPoints: ProvenancedValue<Double>
    var rideCount: Int

    static let empty = Self(
        arrivalMeanAbsoluteError: .unavailable(reason: "No comparable arrival times"),
        energyMeanAbsoluteErrorWh: .unavailable(reason: "No comparable energy measurements"),
        arrivalSoCMeanAbsoluteErrorPoints: .unavailable(reason: "No comparable battery readings"),
        rideCount: 0
    )
}

@MainActor
protocol CockpitScreenState {
    var telemetry: ScooterTelemetry { get }
    var parkedCard: ParkedCardItem? { get }
    var copilotMessages: [CopilotMessage] { get }
    var proposedItinerary: ProposedItineraryCard? { get }
    var accuracy: AccuracySnapshot { get }
    var datebookEvents: [DatebookEvent] { get }
    var datebookTasks: [DatebookTask] { get }
}

@MainActor
@Observable
final class CockpitPreviewState: CockpitScreenState {
    var telemetry: ScooterTelemetry = .unavailable(reason: "Scooter disconnected")
    var parkedCard: ParkedCardItem?
    var copilotMessages: [CopilotMessage] = []
    var proposedItinerary: ProposedItineraryCard?
    var accuracy: AccuracySnapshot = .empty
    var datebookEvents: [DatebookEvent] = []
    var datebookTasks: [DatebookTask] = []

    static func sample(referenceDate: Date = .now) -> CockpitPreviewState {
        let state = CockpitPreviewState()
        let rackID = "preview/rack"
        let origin = GeoCoordinate(latitude: 30.6151563, longitude: -96.3428973)
        let destination = GeoCoordinate(latitude: 30.6207441, longitude: -96.3384771)
        let departure = referenceDate.addingTimeInterval(600)
        let labStart = referenceDate.addingTimeInterval(1_800)
        let arrival = departure.addingTimeInterval(720)
        let stop = StopNode(
            title: "ENG 216 Lab", coordinate: destination, timing: .fixedDeadline(labStart),
            dwellDuration: 3_600, preferredRackID: rackID
        )
        let visit = MultiStopPlan.Visit(
            stop: stop,
            arrival: .estimated(arrival, confidence: 0.7, sampleCount: 0),
            departure: .estimated(labStart.addingTimeInterval(3_600), confidence: 0.7, sampleCount: 0),
            remainingSoCPercent: .unavailable(reason: "Scooter disconnected"),
            rackID: rackID
        )
        let plan = MultiStopPlan(
            origin: origin, visits: [visit],
            departure: .estimated(departure, confidence: 0.7, sampleCount: 0),
            totalEnergyWh: .estimated(24, confidence: 0.5, sampleCount: 0)
        )
        let itinerary = ProposedItineraryCard(
            title: "Ride to lab", plan: plan,
            feasibility: FeasibilityResult(
                status: .undetermined,
                minimumSoCPercent: .unavailable(reason: "Scooter disconnected")
            )
        )
        state.proposedItinerary = itinerary
        state.parkedCard = ParkedCardItem(
            id: rackID, title: "Engineering rack", coordinate: destination, source: .user,
            parkedAt: .unavailable(reason: "No parking time in preview"),
            isLocked: .unavailable(reason: "Scooter disconnected"),
            walkDuration: .estimated(180, confidence: 0.7, sampleCount: 0)
        )
        state.copilotMessages = [
            CopilotMessage(role: .rider, text: "Can I make it to lab?", createdAt: referenceDate),
            CopilotMessage(
                role: .assistant, text: "The route would get you there before lab starts.",
                createdAt: referenceDate, itinerary: itinerary
            )
        ]
        state.datebookEvents = [
            DatebookEvent(
                id: "preview/lab", title: "Engineering Lab",
                start: .estimated(labStart, confidence: 1, sampleCount: 0),
                end: .estimated(labStart.addingTimeInterval(3_600), confidence: 1, sampleCount: 0),
                timeZoneID: "America/Chicago", room: stop.title
            )
        ]
        state.datebookTasks = [
            DatebookTask(
                id: "preview/notebook", title: "Pick up lab notebook",
                dueAt: .estimated(labStart, confidence: 1, sampleCount: 0)
            )
        ]
        return state
    }
}
