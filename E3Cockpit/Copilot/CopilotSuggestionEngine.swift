import Foundation

struct CopilotSuggestion: Identifiable, Equatable, Sendable {
    var id: String { text }
    let topic: String
    let text: String
    let icon: String
}

/// Everything about right now that makes one question likelier than another.
struct CopilotSituation: Sendable {
    var now: Date = .now
    var place: CopilotPlaceKind = .unknown
    var connected = false
    var awake: Bool? = nil
    var locked: Bool? = nil
    var battery: Double? = nil
    var lightsOn: Bool? = nil
    var hasParking = false
    var knowsHome = false
    var knowsCampus = false
    var calendar: Calendar = .current

    var hour: Int { calendar.component(.hour, from: now) }
    var isWeekday: Bool { !calendar.isDateInWeekend(now) }
}

/// Ranks questions by the moment (time, place, scooter) and by what this rider actually does.
enum CopilotSuggestionEngine {
    static let count = 4
    static let followUpCount = 3

    static func openers(_ situation: CopilotSituation, asks: [CopilotAsk]) -> [CopilotSuggestion] {
        var scores: [String: (suggestion: CopilotSuggestion, score: Double)] = [:]
        for item in catalogue(situation) {
            scores[item.suggestion.topic] = (item.suggestion, item.base)
        }
        // The rider's own recurring requests, such as a shop they keep navigating to.
        for ask in asks where scores[ask.topic] == nil && isRepeatable(ask, asks: asks) {
            if let suggestion = learned(ask) { scores[ask.topic] = (suggestion, 0) }
        }
        for (topic, item) in scores {
            scores[topic] = (item.suggestion, item.score + habit(topic, situation: situation, asks: asks))
        }
        let ranked = scores.values.filter { allowed($0.suggestion.topic, situation) }
            .sorted { $0.score == $1.score ? $0.suggestion.text < $1.suggestion.text : $0.score > $1.score }
        return Array(ranked.prefix(count).map(\.suggestion))
    }

    /// What to ask next in this conversation: the model's ideas, then this rider's usual next step,
    /// then what naturally follows the last answer.
    static func followUps(topic: String?, proposed: [String], asked: Set<String>, asks: [CopilotAsk],
                          situation: CopilotSituation) -> [CopilotSuggestion] {
        var result: [CopilotSuggestion] = proposed.map {
            .init(topic: "model", text: $0, icon: "sparkle")
        }
        let known = Dictionary(catalogue(situation).map { ($0.suggestion.topic, $0.suggestion) },
                               uniquingKeysWith: { first, _ in first })
        if let topic {
            let after = asks.filter { $0.previous == topic && $0.topic != topic }
            let usual = Dictionary(grouping: after, by: \.topic).sorted { $0.value.count > $1.value.count }
            for (next, history) in usual where history.count >= 2 {
                if let suggestion = known[next] ?? history.last.flatMap(learned) { result.append(suggestion) }
            }
            result += (next[String(topic.prefix(while: { $0 != ":" }))] ?? []).compactMap { known[$0] }
        }
        result += openers(situation, asks: asks)
        var seen = Set(asked.map(normal))
        return Array(result.filter {
            allowed($0.topic, situation) && $0.topic != topic && seen.insert(normal($0.text)).inserted
        }.prefix(followUpCount))
    }

    private static func normal(_ text: String) -> String {
        text.lowercased().trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    }

    private static let next: [String: [String]] = [
        "report": ["range", "charge", "lock"], "range": ["food", "charge", "report"],
        "food": ["range", "classes", "parking"], "lock": ["powerOff", "parking", "report"],
        "unlock": ["lightsOn", "range"], "powerOn": ["range", "lightsOn", "report"],
        "powerOff": ["parking", "rides"], "lightsOn": ["range", "lock"], "lightsOff": ["powerOff", "lock"],
        "parking": ["lock", "range"], "classes": ["range", "errands", "navCampus"],
        "errands": ["classes", "range"], "rides": ["report", "charge"], "charge": ["range", "rides"],
        "nav": ["range", "lock"]
    ]

    /// Never offer what makes no sense right now.
    private static func allowed(_ topic: String, _ s: CopilotSituation) -> Bool {
        switch topic {
        case "lock": s.connected && s.locked != true
        case "unlock": s.connected && s.locked == true
        case "powerOn": s.awake != true
        case "powerOff": s.connected && s.awake == true
        case "lightsOn": s.awake == true && s.lightsOn == false
        case "lightsOff": s.awake == true && s.lightsOn == true
        case "navHome": s.knowsHome && s.place != .home
        case "navCampus": s.knowsCampus && s.place != .campus
        case "parking": s.hasParking
        default: true
        }
    }

    private static func catalogue(_ s: CopilotSituation) -> [(suggestion: CopilotSuggestion, base: Double)] {
        let hour = s.hour
        let morning = (6..<11).contains(hour)
        let meal = (11..<14).contains(hour) || (17..<21).contains(hour)
        let night = hour >= 20 || hour < 5
        let low = s.battery.map { $0 < 30 } == true
        func item(_ topic: String, _ text: String, _ icon: String, _ base: Double) -> (CopilotSuggestion, Double) {
            (CopilotSuggestion(topic: topic, text: text, icon: icon), base)
        }
        let items: [(CopilotSuggestion, Double)] = [
            item("range", "How far can I go right now?", "gauge.with.dots.needle.33percent", low ? 3 : 1.4),
            item("report", "Full scooter report", "list.bullet.rectangle", s.connected ? 1.3 : 0.8),
            item("food", "Find somewhere new to eat", "fork.knife", meal ? 2.4 : 0.6),
            item("classes", "Can I make all my classes?", "calendar",
                 s.isWeekday && morning ? 3 : s.isWeekday && hour < 16 ? 1.2 : 0.2),
            item("errands", "What errands fit this week?", "list.bullet.clipboard", s.isWeekday ? 0.5 : 1.5),
            item("parking", "Where did I park?", "parkingsign.circle", s.place == .campus ? 1.9 : 0.9),
            item("charge", "Do I need to charge tonight?", "bolt.fill",
                 night && s.place == .home ? 2.8 : low ? 2.6 : night ? 1.5 : 0.3),
            item("navHome", "Navigate home", "house.fill", hour >= 16 ? 2.7 : 1.2),
            item("navCampus", "Navigate to campus", "building.columns.fill",
                 s.isWeekday && morning && s.place == .home ? 3.2 : 0.6),
            item("rides", "Show my recent rides", "chart.xyaxis.line", night ? 0.7 : 0.3),
            item("powerOn", "Turn on my scooter", "power", s.awake == false ? 2.2 : 0.2),
            item("powerOff", "Turn off my scooter", "power", s.place == .home && night ? 2 : 0.4),
            item("lock", "Lock my scooter", "lock.fill", s.place == .campus ? 2.1 : 0.9),
            item("unlock", "Unlock my scooter", "lock.open.fill", 1.6),
            item("lightsOn", "Turn on the deck lights", "sparkles", night ? 2.3 : 0.1),
            item("lightsOff", "Turn off the deck lights", "sparkles", night ? 0.6 : 1.1)
        ]
        return items.map { (suggestion: $0.0, base: $0.1) }
    }

    /// Recent asks count more, and ones made at this hour, day type and place count much more.
    private static func habit(_ topic: String, situation s: CopilotSituation, asks: [CopilotAsk]) -> Double {
        let total = asks.filter { $0.topic == topic }.reduce(0.0) { sum, ask in
            let age = max(0, s.now.timeIntervalSince(ask.date)) / 86_400
            let hourGap = abs(s.calendar.component(.hour, from: ask.date) - s.hour)
            var weight = 0.35
            if min(hourGap, 24 - hourGap) <= 2 { weight += 0.8 }
            if s.calendar.isDateInWeekend(ask.date) != s.isWeekday { weight += 0.2 }
            if s.place != .unknown && ask.place == s.place { weight += 0.6 }
            return sum + weight * pow(0.5, age / 14)
        }
        // Diminishing returns, so one busy afternoon can't take over every slot.
        return 2.2 * log2(1 + total)
    }

    private static func isRepeatable(_ ask: CopilotAsk, asks: [CopilotAsk]) -> Bool {
        ask.opener && ask.text.count <= 60 && asks.filter { $0.topic == ask.topic && $0.opener }.count >= 2
    }

    private static func learned(_ ask: CopilotAsk) -> CopilotSuggestion? {
        if ask.topic.hasPrefix("nav:") {
            let place = ask.topic.dropFirst(4)
            return .init(topic: ask.topic, text: "Navigate to \(place.capitalized)", icon: "map.fill")
        }
        // Only the rider's own standalone wording; "what about that one" means nothing later.
        guard ask.opener, ask.topic.hasPrefix("ask:"), ask.text.count <= 60 else { return nil }
        return .init(topic: ask.topic, text: ask.text, icon: "clock.arrow.circlepath")
    }
}
