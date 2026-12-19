import Foundation

struct ControlScooterArgs: Codable, Equatable, Sendable {
    let action: String
    var value: String? = nil
    /// "asked" when the rider meant for this to happen now, "inferred" when it only seems helpful.
    var certainty: String? = nil
}
struct OpenScreenArgs: Codable, Equatable, Sendable { let screen: String }
struct NavigateArgs: Codable, Equatable, Sendable { let query: String }
struct RideHistoryArgs: Codable, Equatable, Sendable { let limit: Int? }
struct CommandToolResult: Codable, Equatable, Sendable { let success: Bool; let message: String }

extension ControlScooterArgs {
    static let actions = [
        "lock", "unlock", "power_on", "power_off", "deck_lights_on", "deck_lights_off", "light_effect",
        "tail_light", "kick_start_speed_mph", "traction_control", "energy_recovery", "preset", "connect",
        "release_to_segway_app", "units", "voice_guidance", "keep_screen_on", "end_route", "next_stop",
        "save_place"
    ]

    private var text: String { value?.lowercased().trimmingCharacters(in: .whitespaces) ?? "" }

    /// Nil when the model sent something the app cannot do.
    var command: CopilotCommand? {
        switch action {
        case "lock": .lock
        case "unlock": .unlock
        case "power_on": .powerOn
        case "power_off": .powerOff
        case "deck_lights_on": .deckLights(true)
        case "deck_lights_off": .deckLights(false)
        case "connect": .connect
        case "release_to_segway_app": .releaseToSegway
        case "end_route": .endRoute
        case "next_stop": .nextStop
        default: valued
        }
    }

    private var valued: CopilotCommand? {
        switch action {
        case "light_effect":
            guard let effect = AmbientEffect.allCases.first(where: { text.contains($0.label.lowercased()) }) else {
                return nil
            }
            return .lightEffect(effect, RideMode.allCases.first { text.contains($0.rawValue) })
        case "tail_light":
            return text.isEmpty ? nil : .tailLight(text.contains("flash") ? .flashing : .alwaysOn)
        case "kick_start_speed_mph":
            guard let mph = Double(text), (1...5).contains(mph) else { return nil }
            return .kickStart(mph)
        case "traction_control":
            return ["on", "off"].contains(text) ? .traction(text == "on") : nil
        case "energy_recovery":
            return ["low", "medium", "high"].contains(text) ? .recovery(text.capitalized) : nil
        case "preset":
            return text == "campus" ? .preset(.campus) : text == "valet" ? .preset(.valet) : nil
        case "units":
            return text.isEmpty ? nil : .units(metric: ["km", "metric", "kilometers"].contains(text))
        case "voice_guidance":
            return .voice(text == "muted" ? .muted : text == "alerts" ? .alertsOnly : .full)
        case "keep_screen_on":
            return .keepScreenOn(text != "off")
        case "save_place":
            return text == "home" ? .savePlace("home") : text == "campus" ? .savePlace("campus") : nil
        default:
            return nil
        }
    }
}

extension CopilotToolHandlers {
    func controlScooter(_ args: ControlScooterArgs) async -> CommandToolResult {
        guard let command = args.command else {
            return .init(success: false, message: "That action or value isn’t supported.")
        }
        // The model judges meaning. Once other people's text is in the chat, the rider's own words
        // must also back the change, so an event title can never unlock a scooter.
        let trusted = !readOutsideText || CopilotCommandParser.riderAsked(command, in: currentQuery)
        guard args.certainty == "asked", trusted else {
            attach(.confirm(command))
            return .init(success: false, message: "Not done yet. A confirm button is shown under your reply.")
        }
        let result = await execute(command)
        return .init(success: result.success, message: result.message)
    }

    func openScreen(_ args: OpenScreenArgs) async -> CommandToolResult {
        guard let screen = CopilotScreen(rawValue: args.screen) else {
            return .init(success: false, message: "Unknown screen.")
        }
        let result = await execute(.open(screen))
        return .init(success: result.success, message: result.message)
    }

    func navigate(_ args: NavigateArgs) async -> CommandToolResult {
        let result = await execute(.navigate(args.query))
        return .init(success: result.success, message: result.message)
    }
}

extension CopilotToolRegistry {
    static let agentDeclarations: [GeminiFunctionDeclaration] = [
        .init(name: CopilotToolName.getScooterReport.rawValue,
              description: "Show a full visual report of every scooter reading: battery, cells, temperatures, lock, mode, lights, odometer and settings. Use when the rider asks for status, telemetry, stats or diagnostics.",
              parameters: .init(properties: [:], required: [])),
        .init(name: CopilotToolName.controlScooter.rawValue,
              description: "Do something for the rider: lock, unlock, power, lights, tuning, presets, connection, app preferences or route controls. Only when the rider asked for it.",
              parameters: .init(properties: [
                "certainty": .init(type: "STRING", enum: ["asked", "inferred"], description: "asked: the rider wants this done now, however they worded it. inferred: you think it would help, or you are unsure."),
                "action": .init(type: "STRING", enum: ControlScooterArgs.actions),
                "value": .init(type: "STRING", description: "light_effect: breathing, flowing or rainbow, optionally with eco, drive or sport. tail_light: flashing or solid. kick_start_speed_mph: 1 to 5. traction_control and keep_screen_on: on or off. energy_recovery: low, medium or high. preset: campus or valet. save_place: home or campus (saves where they are now). units: miles or km. voice_guidance: on, alerts or muted.")
              ], required: ["action", "certainty"])),
        .init(name: CopilotToolName.openScreen.rawValue,
              description: "Take the rider to a screen in the app.",
              parameters: .init(properties: [
                "screen": .init(type: "STRING", enum: CopilotScreen.allCases.map(\.rawValue))
              ], required: ["screen"])),
        .init(name: CopilotToolName.navigateTo.rawValue,
              description: "Open the map with search results so the rider can pick one and start riding. Use for 'navigate to', 'take me to' and 'directions to'.",
              parameters: .init(properties: [
                "query": .init(type: "STRING", description: "Place name or address, e.g. Kroger")
              ], required: ["query"])),
        .init(name: CopilotToolName.getRideHistory.rawValue,
              description: "Show the rider's recent saved rides.",
              parameters: .init(properties: ["limit": .init(type: "INTEGER")], required: []))
    ]
}
