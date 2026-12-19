import Foundation

enum CopilotIntent: Equatable, Sendable {
    case command(CopilotCommand)
    case scooterReport
    case recentRides
}

/// Understands plain requests on the phone, so they work instantly and without Gemini.
/// It only answers when the whole sentence is unambiguous. Anything else goes to the model.
enum CopilotCommandParser {
    static func parse(_ text: String) -> [CopilotIntent]? {
        let clean = normalize(text)
        guard !clean.isEmpty, !isNegated(clean) else { return nil }
        let parts = clean.replacingOccurrences(of: " and then ", with: " | ")
            .replacingOccurrences(of: " then ", with: " | ")
            .replacingOccurrences(of: " and ", with: " | ")
            .components(separatedBy: " | ").map(trimmed)
        if parts.count > 1 {
            let parsed = parts.compactMap(single)
            if parsed.count == parts.count { return parsed }
            // "go to Kroger and lock up" must not become a search for all of it.
            if parts.dropFirst().contains(where: { single($0) != nil }) { return nil }
        }
        return single(clean).map { [$0] }
    }

    /// Whether the rider's own words ask for this, so a model can't act on text it merely read.
    static func riderAsked(_ command: CopilotCommand, in query: String) -> Bool {
        let clean = normalize(query)
        let words = Set(clean.split(whereSeparator: { !$0.isLetter }).map(String.init))
        func any(_ list: [String]) -> Bool { list.contains(where: words.contains) }
        switch command {
        case .open, .navigate, .units, .voice, .keepScreenOn, .nextStop, .endRoute, .savePlace: return true
        default: break
        }
        let asksOnly = query.hasSuffix("?")
            && ["is ", "are ", "does ", "did ", "what", "how ", "why "].contains(where: clean.hasPrefix)
        guard !isNegated(clean), !asksOnly else { return false }
        switch command {
        case .lock: return any(["lock"])
        case .unlock: return any(["unlock"])
        case .powerOn: return any(["on", "wake", "start"])
        case .powerOff: return any(["off", "shut", "shutdown", "down", "standby", "sleep"])
        case .deckLights: return any(["light", "lights", "underglow", "glow", "led", "leds"])
        case .lightEffect(let effect, _): return any(["light", "lights", effect.label.lowercased()])
        case .tailLight: return any(["tail", "taillight"])
        case .kickStart: return any(["kick", "kickstart"])
        case .traction: return any(["traction", "tcs"])
        case .recovery: return any(["recovery", "regen", "regenerative"])
        case .preset(let preset): return any([preset.rawValue.lowercased(), "preset"])
        case .connect: return any(["connect", "reconnect", "pair"])
        case .releaseToSegway: return any(["disconnect", "release", "segway", "mobility"])
        default: return true
        }
    }

    static func normalize(_ text: String) -> String {
        var clean = text.lowercased().replacingOccurrences(of: "’", with: "'")
        clean = clean.replacingOccurrences(of: "[^a-z0-9'&. ]", with: " ", options: .regularExpression)
        clean = clean.replacingOccurrences(of: "\\.(?![0-9])", with: " ", options: .regularExpression)
        return trimmed(clean.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression))
    }

    private static func trimmed(_ text: String) -> String {
        var clean = text.trimmingCharacters(in: .whitespaces)
        let prefixes = ["hey copilot", "hey", "okay", "ok", "copilot", "please", "can you", "could you",
                        "would you", "will you", "i want you to", "i need you to", "i want to",
                        "i need to", "i'd like to", "go ahead and", "let's", "lets", "yo"]
        let suffixes = ["please", "for me", "right now", "now", "thanks", "thank you", "real quick"]
        var changed = true
        while changed {
            changed = false
            for prefix in prefixes where clean.hasPrefix(prefix + " ") {
                clean = String(clean.dropFirst(prefix.count + 1))
                changed = true
            }
            for suffix in suffixes where clean.hasSuffix(" " + suffix) {
                clean = String(clean.dropLast(suffix.count + 1))
                changed = true
            }
        }
        return clean
    }

    private static func isNegated(_ text: String) -> Bool {
        text.split(separator: " ").contains { ["don't", "dont", "not", "never"].contains(String($0)) }
    }

    /// Captured groups when the pattern covers the whole text.
    private static func match(_ text: String, _ pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: "^(?:\(pattern))$"),
              let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<found.numberOfRanges).map { index in
            Range(found.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }

    private static let thing = "(?:(?:my|the) )?(?:scooter|e3 pro|e3|segway)"
    private static let deck = "(?:(?:my|the) )?(?:(?:deck|ambient|underglow) )?lights?"

    private static func single(_ text: String) -> CopilotIntent? {
        if let report = report(text) { return report }
        if let command = scooter(text) ?? lights(text) ?? settings(text) ?? screen(text) ?? navigation(text) {
            return .command(command)
        }
        return nil
    }

    private static func report(_ text: String) -> CopilotIntent? {
        let lead = "(?:(?:show|give|tell|read)(?: me)? |what(?:'s| is| are) )?"
        let owner = "(?:all (?:of )?)?(?:(?:the|my) )?(?:(?:full|complete|entire|whole|all|current) )?"
        let kind = "(?:(?:scooter|e3|segway)(?:'s)? )?(?:telemetry|diagnostics|status|stats|readings|report)"
        if match(text, lead + owner + kind + "(?: report| readout)?") != nil
            || match(text, "(?:tell me )?everything (?:about )?" + thing) != nil
            || match(text, "how(?:'s| is) " + thing + "(?: doing)?") != nil {
            return .scooterReport
        }
        if match(text, "(?:show |list )?(?:me )?(?:my )?(?:recent |past |last )rides") != nil
            || match(text, "(?:show |list )(?:me )?(?:my )?rides") != nil {
            return .recentRides
        }
        return nil
    }

    private static func scooter(_ text: String) -> CopilotCommand? {
        let target = "(?: (?:\(thing)|it))?"
        if match(text, "lock(?: up)?" + target) != nil { return .lock }
        if match(text, "unlock" + target) != nil { return .unlock }
        let off = "(?:turn|shut|power|switch) off \(thing)|(?:turn|shut|power|switch) \(thing) (?:off|down)"
        if match(text, off + "|(?:power|shut) down \(thing)") != nil { return .powerOff }
        let on = "(?:turn|power|switch) on \(thing)|(?:turn|power|switch) \(thing) on"
        if match(text, on + "|wake(?: up)? \(thing)|wake \(thing) up") != nil { return .powerOn }
        if let m = match(text, "(?:turn |switch )?(on|off) traction control|(?:turn |switch )?traction control (on|off)") {
            return .traction((m[1] + m[2]) == "on")
        }
        if let m = match(text, "set (?:the )?(?:energy )?(?:recovery|regen) to (low|medium|high)") {
            return .recovery(m[1].capitalized)
        }
        if let m = match(text, "set (?:the )?kick ?start(?: speed)? to ([0-9](?:\\.[05])?)(?: mph)?"),
           let mph = Double(m[1]), (1...5).contains(mph) { return .kickStart(mph) }
        if let m = match(text, "(?:(?:apply|use|switch to|set) )?(?:the )?(campus|valet) (?:mode|preset)") {
            return .preset(m[1] == "campus" ? .campus : .valet)
        }
        if match(text, "(?:re)?connect(?: to)?(?: \(thing))?") != nil { return .connect }
        let segway = "(?: (?:to|for) (?:the )?segway(?: mobility)?(?: app)?)?"
        if match(text, "(?:disconnect|release)(?: from)? \(thing)" + segway) != nil { return .releaseToSegway }
        return nil
    }

    private static func lights(_ text: String) -> CopilotCommand? {
        if let m = match(text, "(?:turn|switch) (on|off) \(deck)") { return .deckLights(m[1] == "on") }
        if let m = match(text, "(?:(?:turn|switch) )?\(deck) (on|off)") { return .deckLights(m[1] == "on") }
        if let m = match(text, "(?:(?:set|change|make) )?\(deck) (?:to )?(breathing|flowing|rainbow)")
            ?? match(text, "(?:(?:set|use) )?(breathing|flowing|rainbow) lights?") {
            let effect: AmbientEffect = m[1] == "breathing" ? .breathing : m[1] == "flowing" ? .flowing : .rainbow
            return .lightEffect(effect, nil)
        }
        if let m = match(text, "(?:set |make )?(?:(?:my|the) )?tail ?lights? (?:to )?(flashing|flash|solid|always on)") {
            return .tailLight(m[1].hasPrefix("flash") ? .flashing : .alwaysOn)
        }
        return nil
    }

    private static func settings(_ text: String) -> CopilotCommand? {
        if let m = match(text, "(?:use|switch to|show)(?: in)? (kilometers|kilometres|km|metric|miles|imperial)") {
            return .units(metric: !["miles", "imperial"].contains(m[1]))
        }
        if match(text, "(?:mute|silence)(?: the)? (?:voice|navigation|directions|voice guidance)") != nil {
            return .voice(.muted)
        }
        if match(text, "unmute(?: the)?(?: voice| navigation| directions| voice guidance)?") != nil {
            return .voice(.full)
        }
        if match(text, "keep (?:the )?screen (?:on|awake)") != nil { return .keepScreenOn(true) }
        if match(text, "(?:end|stop|cancel)(?: the| my)? (?:route|navigation|trip|directions)") != nil { return .endRoute }
        if match(text, "(?:skip to (?:the )?)?next stop") != nil { return .nextStop }
        return nil
    }

    private static func screen(_ text: String) -> CopilotCommand? {
        let verbs = "(?:open|go to|take me to|show me|show|bring up|pull up)(?: up)?"
        let names = "(home|settings|maps?|cockpit|controls(?: & lights| lights)?|light controls"
            + "|battery(?: health| charging)?|ride history|trip planner|planner|trips)"
        guard let m = match(text, verbs + " (?:the |my )?" + names + "(?: screen| page| menu)?") else { return nil }
        let name = m[1]
        if name == "home" { return .open(.home) }
        if name == "settings" { return .open(.settings) }
        if name.hasPrefix("map") { return .open(.maps) }
        if name == "cockpit" { return .open(.cockpit) }
        if name.contains("control") { return .open(.controls) }
        if name.hasPrefix("battery") { return .open(.battery) }
        if name == "ride history" { return .open(.history) }
        return .open(.planner)
    }

    private static func navigation(_ text: String) -> CopilotCommand? {
        if let m = match(text, "(?:navigate|take me|directions|get me|go|ride)(?: back)?(?: to)? (home|campus)") {
            return .navigate(m[1])
        }
        if let m = match(text, "(?:this is|set this as|save this as) (?:my )?(home|campus|school|college)") {
            return .savePlace(m[1] == "home" ? "home" : "campus")
        }
        let verbs = "(?:navigate|directions|get(?: me)? directions|route(?: me)?|take me|bring me|go|ride|drive me)"
        guard let m = match(text, verbs + "(?: over)? to (.+)|navigate (.+)") else { return nil }
        var query = m[1] + m[2]
        let fillers = ["the nearest ", "the closest ", "nearest ", "closest ", "a nearby ", "a ", "an ", "the "]
        if let filler = fillers.first(where: query.hasPrefix) { query = String(query.dropFirst(filler.count)) }
        // Places only the model can resolve from history or schedule.
        let vague = ["home", "there", "it", "work", "school", "class", "somewhere"]
        guard query.count >= 2, !vague.contains(query), !query.hasPrefix("my "), !query.hasPrefix("somewhere "),
              !query.contains(" where "), !query.hasSuffix(" nearby to eat"),
              query.range(of: " (and|then) (lock|unlock|turn|power|wake|set|open|show)\\b|after i ", options: .regularExpression) == nil
        else { return nil }
        return .navigate(query)
    }
}
