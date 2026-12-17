import Foundation
import Observation

/// Keep the input source with the reply even after the scooter reconnects.
struct CopilotEntry: Identifiable, Sendable {
    var id: UUID { message.id }
    var message: CopilotMessage
    var scooterSource: DataProvenance?
    var contextSource: DataProvenance?
    var details: CopilotTripDetails?
    var parking: ParkedCardItem?
}

@MainActor @Observable
final class CopilotSession {
    static let prompts = [
        "Find somewhere new to eat", "Can I make all my classes?",
        "Where did I park last time?", "Optimize errands this week"
    ]
    var entries: [CopilotEntry] = []
    var respond: ((String) async throws -> CopilotEntry)?
    var onAccept: ((ProposedItineraryCard) -> Void)?
    var onDecline: ((ProposedItineraryCard) -> Void)?
    private(set) var waiting = false
    var actionError: String?

    func ask(_ input: String, ride: CockpitRide) {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ride.data.moving, !waiting, !query.isEmpty else { return }
        actionError = nil
        entries.append(.init(message: .init(role: .rider, text: query, createdAt: .now)))
        guard let respond else {
            let reply: String
            if query.lowercased().contains("park") {
                reply = ride.data.parking.map { "Last saved parking spot · " + $0.title }
                    ?? "There’s no saved parking spot yet."
            } else if query == Self.prompts[3], let errand = ride.data.errand {
                entries.append(.init(message: .init(role: .assistant,
                    text: errand.value ?? "No errand estimate available.", createdAt: .now),
                    contextSource: errand.provenance))
                return
            } else {
                reply = "Trip recommendations are offline. I can check your last saved parking spot."
            }
            entries.append(.init(message: .init(role: .assistant, text: reply, createdAt: .now)))
            return
        }
        waiting = true
        Task { @MainActor in
            defer { waiting = false }
            do {
                let answer = try await respond(query)
                entries.append(answer)
            } catch {
                entries.append(.init(message: .init(role: .assistant,
                    text: "Couldn’t load a recommendation. Try again.", createdAt: .now)))
            }
        }
    }

    func perform(_ action: CopilotItineraryCard.Action, entry: CopilotEntry, ride: CockpitRide) -> Bool {
        guard !ride.data.moving, let card = entry.message.itinerary,
              let index = entries.firstIndex(where: { $0.id == entry.id }),
              entries[index].message.itinerary == card else { return false }
        actionError = nil
        switch action {
        case .decline:
            entries[index].message.itinerary = nil
            entries[index].details = nil
            entries[index].message.text = "Recommendation dismissed."
            onDecline?(card)
        case .accept:
            guard card.feasibility.status != .infeasible, !card.plan.visits.isEmpty else { return false }
            if let latest = entry.details?.latestDeparture.value, latest < .now {
                actionError = "The leave-by time has passed. Request a fresh plan."
                return false
            }
            ride.planning.result = PlannerResult(plan: card.plan, feasibility: card.feasibility,
                                                maximumDwell: [:], returnGains: [:])
            ride.data.departure = card
            onAccept?(card)
        case .start:
            guard card.feasibility.status != .infeasible, let first = card.plan.visits.first,
                  let start = ride.planning.start else { return false }
            let candidate = DetourCandidate(stop: first.stop, proposedPlan: card.plan,
                addedDuration: .unavailable(reason: "No comparison route"),
                addedEnergyWh: .unavailable(reason: "No comparison route"), feasibility: card.feasibility)
            guard start(candidate, .roundTrip) else {
                actionError = "Route no longer available or feasible. Request a fresh plan."
                return false
            }
        }
        return true
    }
}
