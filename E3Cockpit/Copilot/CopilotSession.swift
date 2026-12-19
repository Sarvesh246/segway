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
    var action: CopilotAction?
    /// The question to answer again once the action succeeds.
    var followUp: String?
    var cards: [CopilotAttachment] = []
    var topic: String?
    /// The model's guesses at what comes next.
    var followUps: [String] = []
}

@MainActor @Observable
final class CopilotSession {
    static let errandPrompt = "Optimize errands this week"
    static let prompts = [
        "Find somewhere new to eat", "Can I make all my classes?",
        "Where did I park last time?", errandPrompt
    ]
    /// Set by the app; previews and tests learn nothing.
    var habits: CopilotHabitStore?
    var entries: [CopilotEntry] = []
    var respond: ((String) async throws -> CopilotEntry)?
    var onAccept: ((ProposedItineraryCard) -> Void)?
    var onDecline: ((ProposedItineraryCard) -> Void)?
    private(set) var waiting = false
    var actionError: String?
    var onReset: (() -> Void)?
    /// The accepted plan stays startable from the planner after the chat is cleared.
    private(set) var accepted: CopilotEntry?
    private var generation = 0

    func reset() {
        generation += 1
        entries = []
        waiting = false
        actionError = nil
        onReset?()
    }

    func ask(_ input: String, ride: CockpitRide) {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ride.data.moving, !waiting, !query.isEmpty else { return }
        actionError = nil
        entries.append(.init(message: .init(role: .rider, text: query, createdAt: .now)))
        guard respond != nil else {
            let reply: String
            if query.lowercased().contains("park") {
                reply = ride.data.parking.map { "Last saved parking spot · " + $0.title }
                    ?? "There’s no saved parking spot yet."
            } else if query == Self.errandPrompt, let errand = ride.data.errand {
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
        answer(query, learn: ride)
    }

    private func answer(_ query: String, learn ride: CockpitRide? = nil) {
        guard let respond else { return }
        let turn = generation
        waiting = true
        Task { @MainActor in
            let reply: CopilotEntry
            do {
                reply = try await respond(query)
            } catch {
                reply = .init(message: .init(role: .assistant,
                    text: "Sorry, I couldn’t answer that. Try again.", createdAt: .now))
            }
            // A reply to a cleared chat must not reappear in the new one.
            guard turn == generation else { return }
            entries.append(reply)
            waiting = false
            if let ride { record(query, topic: reply.topic, ride: ride) }
        }
    }

    private func record(_ query: String, topic: String?, ride: CockpitRide) {
        guard let habits, let topic else { return }
        let earlier = entries.dropLast(2).last { $0.message.role == .assistant }?.topic
        habits.record(.init(topic: topic, text: query, date: .now,
                            place: habits.kind(of: ride.riderPosition ?? ride.camera.value?.target),
                            previous: earlier, opener: earlier == nil && entries.count <= 2))
    }

    /// What to offer: four openers for an empty chat, then likely next questions.
    func suggestions(ride: CockpitRide, here: GeoCoordinate?, now: Date = .now) -> [CopilotSuggestion] {
        let store = habits ?? CopilotHabitStore()
        let data = ride.data
        let t = data.telemetry
        let situation = CopilotSituation(
            now: now, place: store.kind(of: here ?? ride.riderPosition), connected: data.connected,
            awake: data.connected ? t.isScooterAwake.live : nil,
            locked: t.isLocked.displayed(connected: data.connected).value,
            battery: t.stateOfChargePercent.displayed(connected: data.connected).value,
            lightsOn: t.ambient.enabled.displayed(connected: data.connected).value,
            hasParking: data.parking != nil,
            knowsHome: store.coordinate(of: .home) != nil, knowsCampus: store.coordinate(of: .campus) != nil
        )
        guard let last = entries.last(where: { $0.message.role == .assistant }) else {
            return CopilotSuggestionEngine.openers(situation, asks: store.asks)
        }
        return CopilotSuggestionEngine.followUps(
            topic: last.topic, proposed: last.followUps,
            asked: Set(entries.filter { $0.message.role == .rider }.map(\.message.text)),
            asks: store.asks, situation: situation)
    }

    /// The rider's yes or no to an offered action.
    func resolve(_ entry: CopilotEntry, approved: Bool, ride: CockpitRide) {
        guard !ride.data.moving, !waiting,
              let index = entries.firstIndex(where: { $0.id == entry.id }),
              let action = entries[index].action else { return }
        entries[index].action = nil
        guard approved, action == .wakeScooter, let wake = ride.copilotWake else { return }
        let question = entries[index].followUp ?? "What is my range?"
        let turn = generation
        actionError = nil
        waiting = true
        Task { @MainActor in
            let failure = await wake()
            guard turn == generation else { return }
            waiting = false
            if let failure {
                entries.append(.init(message: .init(role: .assistant, text: failure, createdAt: .now),
                                     action: .wakeScooter, followUp: question))
            } else {
                answer("My scooter is on now. Please answer my earlier question: " + question)
            }
        }
    }

    /// The rider's tap on a proposed command.
    func confirm(_ attachment: UUID, in entryID: UUID, ride: CockpitRide) {
        guard !ride.data.moving, !waiting, let agent = ride.agent,
              let index = entries.firstIndex(where: { $0.id == entryID }),
              let slot = entries[index].cards.firstIndex(where: { $0.id == attachment }),
              case .confirm(let command) = entries[index].cards[slot].card else { return }
        let turn = generation
        waiting = true
        Task { @MainActor in
            let result = await agent.run(command)
            guard turn == generation else { return }
            waiting = false
            guard let index = entries.firstIndex(where: { $0.id == entryID }),
                  let slot = entries[index].cards.firstIndex(where: { $0.id == attachment }) else { return }
            entries[index].cards[slot].card = .status(command, result)
        }
    }

    func perform(_ action: CopilotItineraryCard.Action, entry: CopilotEntry, ride: CockpitRide) -> Bool {
        let index = entries.firstIndex(where: { $0.id == entry.id })
        let current = index.map { entries[$0] } ?? (action == .start ? accepted : nil)
        guard !ride.data.moving, let card = entry.message.itinerary,
              current?.id == entry.id, current?.message.itinerary == card else { return false }
        actionError = nil
        switch action {
        case .decline:
            guard let index else { return false }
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
            accepted = entry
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
