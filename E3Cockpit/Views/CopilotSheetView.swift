import SwiftUI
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

struct CopilotSheetView: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics
    let ride: CockpitRide
    var mobilityService: MobilityCopilotService? = nil
    var onStart: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var typing: Bool
    @State private var draft = ""
    private var session: CopilotSession { ride.copilot }

    var body: some View {
        VStack(spacing: S.sm) {
            HStack(spacing: S.sm) {
                Image(systemName: "waveform")
                Text("Copilot").font(F.reading)
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark").gloveTapTarget() }
                    .accessibilityLabel("Close Copilot")
            }
            if ride.data.moving {
                Spacer()
                Label("Park to use Copilot", systemImage: "lock.fill")
                Spacer()
            } else {
                transcript
                if let error = session.actionError {
                    Text(error).font(F.pill).foregroundStyle(P.caution)
                }
                composer
            }
        }
        .padding(.horizontal, S.lg).padding(.bottom, S.sm)
        .font(F.detail).monospacedDigit().foregroundStyle(P.textPrimary)
        .tint(P.powerDraw).buttonStyle(.plain)
        .background(P.canvas.ignoresSafeArea()).preferredColorScheme(.dark)
        .onChange(of: ride.data.moving, initial: true) { _, moving in
            if moving { typing = false; dismiss() }
        }
        .onAppear {
            mobilityService?.attach(to: session, ride: ride)
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: S.lg) {
                    if session.entries.isEmpty {
                        Text("Quick prompts").font(F.pill).foregroundStyle(P.textSecondary)
                        VStack(alignment: .leading, spacing: S.sm) { chips }
                    }
                    ForEach(session.entries) { entry in
                        row(entry).id(entry.id)
                    }
                    if session.waiting {
                        Label("Checking trip data…", systemImage: "clock").foregroundStyle(P.textSecondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: session.entries.last?.id) { _, id in
                if let id { proxy.scrollTo(id, anchor: .top) }
            }
        }
    }

    private func row(_ entry: CopilotEntry) -> some View {
        let message = entry.message
        return VStack(alignment: .leading, spacing: S.sm) {
            Rectangle().fill(P.hairline).frame(height: M.hairlineWidth)
            Text(message.role == .rider ? "You" : "Copilot").font(F.pill).foregroundStyle(P.textSecondary)
            if let source = entry.scooterSource {
                Text("Scooter").font(F.pill).provenancePill(for: source)
            }
            if let source = entry.contextSource { ProvenancePill(source: source) }
            Text(message.text).fixedSize(horizontal: false, vertical: true)
            if let spot = entry.parking, spot.coordinate.isValid {
                GoogleMapBridgeView(
                    camera: .init(target: spot.coordinate, tilt: 0),
                    layers: .init(racks: [.init(title: spot.title, coordinate: spot.coordinate)])
                )
                .frame(height: DesignSystem.Dashboard.heroHeight)
                .clipShape(RoundedRectangle(cornerRadius: M.controlRadius))
                TelemetryReadout(reading: spot.parkedAt, font: F.detail) {
                    Text($0.formatted(date: .abbreviated, time: .shortened))
                }
            }
            if message.role == .assistant, let card = message.itinerary {
                CopilotItineraryCard(card: card, details: entry.details,
                    canStart: ride.planning.start != nil, accepted: ride.data.departure == card) { action in
                    guard session.perform(action, entry: entry, ride: ride) else { return }
                    if action == .start { dismiss(); onStart?() }
                }
            }
        }
    }

    private var chips: some View {
        ForEach(CopilotSession.prompts, id: \.self) { prompt in
            Button { submit(prompt) } label: {
                Text(prompt).multilineTextAlignment(.leading).padding(.horizontal, S.lg)
                    .gloveTapTarget().background(P.surface1, in: M.capsule)
                    .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
            }
        }.disabled(session.waiting)
    }

    private var composer: some View {
        VStack(spacing: S.sm) {
            if !session.entries.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: S.sm) { chips }
                }
            }
            HStack(spacing: S.xs) {
                TextField("Ask Copilot", text: $draft)
                    .focused($typing).submitLabel(.send).onSubmit { submit(draft) }
                    .padding(.leading, S.lg)
                Button { submit(draft) } label: {
                    Image(systemName: "arrow.up").gloveTapTarget()
                }
                .accessibilityLabel("Send")
                .disabled(session.waiting || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.background(P.surface1, in: RoundedRectangle(cornerRadius: M.controlRadius))
        }
    }

    private func submit(_ text: String) {
        guard !ride.data.moving, !session.waiting else { return }
        typing = false
        session.ask(text, ride: ride)
        if text == draft { draft = "" }
    }
}
