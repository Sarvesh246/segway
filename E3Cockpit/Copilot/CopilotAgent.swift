import Foundation
import SwiftData

extension CopilotToolHandlers {
    var usesMetric: Bool { UserDefaults.standard.bool(forKey: "controls.metric") }

    func attach(_ card: CopilotCard) {
        cards.append(.init(card: card))
    }

    @discardableResult
    func attachScooterReport() async -> CopilotScooterReport {
        let settings = ride.data.connected ? await ride.agent?.controllerSettings() : nil
        let report = CopilotReportBuilder.build(ride: ride, settings: settings, metric: usesMetric)
        attach(.report(report))
        if ride.needsWake { wantsWake = true }
        return report
    }

    /// Runs the command and records what really happened.
    @discardableResult
    func execute(_ command: CopilotCommand) async -> CopilotCommandResult {
        let result: CopilotCommandResult
        note(command.topic)
        if ride.data.moving {
            result = .failed("Come to a stop first.")
        } else if case .savePlace(let name) = command {
            result = await savePlace(name)
        } else if case .navigate(let query) = command, let place = savedPlace(for: query), let agent = ride.agent {
            agent.show(place: place)
            result = .done("Opening the route to \(place.title.lowercased()).")
        } else if case .navigate(let query) = command, ["home", "campus"].contains(query.lowercased()) {
            result = .failed("I don’t know where \(query) is yet. When you’re there, tell me “this is \(query)”.")
        } else if let agent = ride.agent {
            result = await agent.run(command)
        } else {
            result = .failed("Reopen Segway + and try again.")
        }
        attach(.status(command, result))
        return result
    }

    @discardableResult
    func attachRecentRides(limit: Int = 5) -> [CopilotRideRow] {
        let records = (try? modelContext?.fetch(FetchDescriptor<TripRecord>(
            sortBy: [SortDescriptor(\.rideStartedAt, order: .reverse)]))) ?? []
        let scale = usesMetric ? 1.609344 : 1
        let unit = usesMetric ? " km" : " mi"
        let rows: [CopilotRideRow] = records.prefix(max(1, min(10, limit))).map { record in
            let distance = record.distanceMiles?.value.map {
                ($0 * scale).formatted(.number.precision(.fractionLength(1))) + unit
            }
            return CopilotRideRow(
                id: record.id, date: record.rideStartedAt, distance: distance ?? "—",
                minutes: record.actual.arrival.value.map { max(0, Int($0.timeIntervalSince(record.rideStartedAt) / 60)) }
            )
        }
        if !rows.isEmpty { attach(.rides(rows)) }
        return rows
    }

    func attachPlaces(_ candidates: [DestinationCandidateDTO]) {
        let scale = usesMetric ? 1.609344 : 1
        let unit = usesMetric ? " km" : " mi"
        let places = candidates.prefix(5).map { item in
            CopilotPlace(
                id: item.placeID, title: item.name,
                coordinate: .init(latitude: item.coordinate.latitude, longitude: item.coordinate.longitude),
                distance: item.distanceMiles.map {
                    ($0 * scale).formatted(.number.precision(.fractionLength(1))) + unit
                },
                reachable: item.reachable
            )
        }
        if !places.isEmpty { attach(.places(Array(places))) }
    }
}

extension MobilityCopilotService {
    /// Answers a plain request entirely on the phone.
    func handleLocally(_ intents: [CopilotIntent], query: String) async -> CopilotEntry {
        handlers.beginTurn(query: query)
        var lines: [String] = []
        for intent in intents {
            switch intent {
            case .command(let command):
                lines.append(await handlers.execute(command).message)
            case .scooterReport:
                handlers.note("report")
                let report = await handlers.attachScooterReport()
                lines.append(report.battery.value == nil
                    ? "I don’t have a battery reading yet. Connect your scooter for live numbers."
                    : report.battery.provenance.isStale
                        ? "Here’s your scooter, using the last readings I have."
                        : "Here’s everything your scooter is reporting.")
            case .recentRides:
                handlers.note("rides")
                lines.append(handlers.attachRecentRides().isEmpty
                    ? "No saved rides yet." : "Here are your latest rides.")
            }
        }
        // Command cards already say what happened; don't repeat them in the bubble.
        let onlyCommands = handlers.cards.allSatisfy { if case .status = $0.card { true } else { false } }
            && !handlers.cards.isEmpty
        let spoken = lines.joined(separator: " ")
        remember(query, reply: spoken)
        var entry = CopilotEntry(message: .init(role: .assistant, text: onlyCommands ? "" : spoken, createdAt: .now))
        entry.cards = handlers.cards
        entry.topic = handlers.topics.first
        if handlers.wantsWake && handlers.ride.canOfferWake {
            entry.action = .wakeScooter
            entry.followUp = query
        }
        return entry
    }
}
