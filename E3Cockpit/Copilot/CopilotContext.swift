import Foundation

extension CopilotCommand {
    /// What this was about, for learning habits.
    var topic: String {
        switch self {
        case .lock: "lock"
        case .unlock: "unlock"
        case .powerOn: "powerOn"
        case .powerOff: "powerOff"
        case .deckLights(let on): on ? "lightsOn" : "lightsOff"
        case .lightEffect: "lightsOn"
        case .navigate(let query):
            switch query.lowercased() {
            case "home": "navHome"
            case "campus", "school", "college": "navCampus"
            default: "nav:" + query.lowercased()
            }
        case .open(.history): "rides"
        case .open(.battery): "charge"
        default: "other"
        }
    }
}

extension CopilotToolHandlers {
    func note(_ topic: String) {
        if topic != "other" { topics.append(topic) }
    }

    /// Learns from the tool the model chose, which reflects meaning rather than wording.
    func note(tool: CopilotToolName) {
        switch tool {
        case .getScooterReport: note("report")
        case .getPersonalizedRange: note("range")
        case .searchDestinations: note("food")
        case .getDatebookSchedule: note("classes")
        case .findCrossDayErrandMatches: note("errands")
        case .findScooterParking, .searchLocationMemory: note("parking")
        case .getRideHistory: note("rides")
        default: break
        }
        // These bring in text other people wrote: event titles, place names.
        if [.getDatebookSchedule, .searchDestinations, .getDestinationDetails,
            .findCrossDayErrandMatches, .findScooterParking].contains(tool) {
            readOutsideText = true
        }
    }

    /// Home and campus are places the app knows, not search terms.
    func savedPlace(for query: String) -> StopNode? {
        let kind: CopilotPlaceKind? = switch query.lowercased() {
        case "home", "my home": .home
        case "campus", "school", "college": .campus
        default: nil
        }
        guard let kind, let coordinate = habits.coordinate(of: kind) else { return nil }
        return StopNode(title: kind == .home ? "Home" : "Campus", coordinate: coordinate)
    }

    func savePlace(_ name: String) async -> CopilotCommandResult {
        guard let origin = await resolveOrigin(), origin.source == .liveGPS else {
            return .failed("I need your current location for that. Allow location and try again.")
        }
        let kind: CopilotPlaceKind = name == "home" ? .home : .campus
        habits.setPlace(kind, at: origin.coordinate)
        return .done("Saved this spot as \(kind == .home ? "home" : "campus").")
    }

    /// The readings and habits the model needs to answer without guessing.
    func situationLines() -> [String] {
        let report = CopilotReportBuilder.build(ride: ride, settings: nil, metric: usesMetric)
        let readings = report.sections.flatMap(\.rows).compactMap { row in
            row.value.value.map { "\(row.label): \($0)\(row.value.provenance.isStale ? " (last known)" : "")" }
        }
        var lines: [String] = []
        if !readings.isEmpty { lines.append("Readings: " + readings.joined(separator: "; ")) }
        let here = ride.riderPosition
        lines.append("Rider is at: \(habits.kind(of: here).rawValue)")
        for kind in [CopilotPlaceKind.home, .campus] where habits.coordinate(of: kind) != nil {
            lines.append("Known place: \(kind.rawValue) (navigate_to \"\(kind.rawValue)\" works)")
        }
        let recent = habits.asks.suffix(8).map(\.text)
        if !recent.isEmpty { lines.append("Rider's recent questions: " + recent.joined(separator: " / ")) }
        return lines
    }
}

/// The model ends its reply with a line of likely next questions; the chat shows them as buttons.
enum CopilotReplyParser {
    static func split(_ reply: String) -> (text: String, next: [String]) {
        var lines = reply.components(separatedBy: .newlines)
        guard let index = lines.lastIndex(where: { marker($0) != nil }), let rest = marker(lines[index]) else {
            return (reply.trimmingCharacters(in: .whitespacesAndNewlines), [])
        }
        lines.remove(at: index)
        let next = rest.components(separatedBy: "|")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " *\"`-")) }
            .filter { !$0.isEmpty && $0.count <= 60 }
        return (lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
                Array(next.prefix(3)))
    }

    private static func marker(_ line: String) -> String? {
        let clean = line.trimmingCharacters(in: CharacterSet(charactersIn: " *`"))
        guard clean.uppercased().hasPrefix("NEXT:") else { return nil }
        return String(clean.dropFirst(5))
    }
}

extension Array where Element == CopilotAttachment {
    /// Kept in the chat history so "the second one" and "undo that" mean something.
    var memoryNote: String {
        let notes = compactMap { attachment -> String? in
            switch attachment.card {
            case .places(let places):
                "places shown: " + places.enumerated().map { "\($0.offset + 1). \($0.element.title)" }
                    .joined(separator: ", ")
            case .status(let command, let result):
                "\(command.title): \(result.success ? "done" : "failed")"
            case .confirm(let command): "\(command.title): awaiting confirm button"
            case .report: "full scooter report shown"
            case .rides: "recent rides shown"
            }
        }
        return notes.isEmpty ? "" : "\n[" + notes.joined(separator: "; ") + "]"
    }
}
