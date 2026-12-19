import Foundation

@MainActor
final class CopilotToolRegistry {
    private let handlers: CopilotToolHandlers
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    init(handlers: CopilotToolHandlers) {
        self.handlers = handlers
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        self.encoder = enc
    }

    var declarations: [GeminiFunctionDeclaration] {
        Self.allDeclarations + Self.agentDeclarations
    }

    func declarationsJSONData() throws -> Data {
        try encoder.encode(declarations)
    }

    func execute(toolName: String, argumentsJSON: Data) async -> Data {
        guard let tool = CopilotToolName(rawValue: toolName) else {
            return encodeError(tool: toolName, error: "unknown_tool", detail: "Unsupported tool name '\(toolName)'.")
        }
        handlers.note(tool: tool)
        do {
            switch tool {
            case .getScooterStatus:
                handlers.wantsWake = true
                return try encoder.encode(handlers.getScooterStatus())
            case .getPersonalizedRange:
                handlers.wantsWake = true
                let args = try decode(PersonalizedRangeArgs.self, from: argumentsJSON)
                return try encoder.encode(handlers.getPersonalizedRange(args))
            case .searchDestinations:
                let args = try decode(SearchDestinationsArgs.self, from: argumentsJSON)
                let found = try await handlers.searchDestinations(args)
                handlers.attachPlaces(found.candidates)
                return try encoder.encode(found)
            case .getDestinationDetails:
                let args = try decode(DestinationDetailsArgs.self, from: argumentsJSON)
                return try encoder.encode(handlers.getDestinationDetails(args))
            case .findScooterParking:
                let args = try decode(FindScooterParkingArgs.self, from: argumentsJSON)
                return try encoder.encode(try handlers.findScooterParking(args))
            case .calculateRoutes:
                let args = try decode(CalculateRoutesArgs.self, from: argumentsJSON)
                return try encoder.encode(handlers.calculateRoutes(args))
            case .estimateTripMetrics:
                let args = try decode(EstimateTripMetricsArgs.self, from: argumentsJSON)
                guard let result = handlers.estimateTripMetrics(args) else {
                    return encodeError(tool: toolName, error: "route_not_found", detail: "Unknown route_id '\(args.route_id)'.")
                }
                return try encoder.encode(result)
            case .evaluateMultiStopFeasibility:
                let args = try decode(EvaluateMultiStopArgs.self, from: argumentsJSON)
                return try encoder.encode(try await handlers.evaluateMultiStop(args))
            case .getDatebookSchedule:
                let args = try decode(GetDatebookScheduleArgs.self, from: argumentsJSON)
                return try encoder.encode(try await handlers.getSchedule(args))
            case .searchLocationMemory:
                let args = try decode(SearchLocationMemoryArgs.self, from: argumentsJSON)
                return try encoder.encode(handlers.searchLocationMemory(args))
            case .getRiderPreferences:
                return try encoder.encode(handlers.getRiderPreferences())
            case .findCrossDayErrandMatches:
                let args = try decode(FindCrossDayErrandsArgs.self, from: argumentsJSON)
                return try encoder.encode(await handlers.findCrossDayErrandMatches(args))
            case .explainRecommendation:
                let args = try decode(ExplainRecommendationArgs.self, from: argumentsJSON)
                guard let result = handlers.explainRecommendation(args) else {
                    return encodeError(tool: toolName, error: "not_found", detail: "Unknown recommendation_id '\(args.recommendation_id)'.")
                }
                return try encoder.encode(result)
            case .proposeItinerary:
                let args = try decode(ProposeItineraryArgs.self, from: argumentsJSON)
                return try encoder.encode(try await handlers.proposeItinerary(args))
            case .getCurrentLocation:
                return try encoder.encode(await handlers.getCurrentLocation())
            case .requestScooterWake:
                handlers.wantsWake = true
                let offered = handlers.ride.canOfferWake
                return try encoder.encode(WakeRequestResult(
                    buttonShown: offered,
                    note: offered ? "A Turn on scooter button appears under your reply."
                        : "No button: the scooter is already on, or it cannot be turned on right now."))
            case .getScooterReport:
                await handlers.attachScooterReport()
                handlers.wantsWake = true
                return try encoder.encode(handlers.getScooterStatus())
            case .controlScooter:
                let args = try decode(ControlScooterArgs.self, from: argumentsJSON)
                return try encoder.encode(await handlers.controlScooter(args))
            case .openScreen:
                let args = try decode(OpenScreenArgs.self, from: argumentsJSON)
                return try encoder.encode(await handlers.openScreen(args))
            case .navigateTo:
                let args = try decode(NavigateArgs.self, from: argumentsJSON)
                return try encoder.encode(await handlers.navigate(args))
            case .getRideHistory:
                let args = try decode(RideHistoryArgs.self, from: argumentsJSON)
                let rows = handlers.attachRecentRides(limit: args.limit ?? 5)
                let list = rows.map { "\($0.date.formatted(date: .abbreviated, time: .shortened)): \($0.distance)" }
                return try encoder.encode(CommandToolResult(
                    success: true, message: rows.isEmpty ? "No saved rides." : list.joined(separator: "; ")))
            }
        } catch let error as DecodingError {
            return encodeError(tool: toolName, error: "invalid_arguments", detail: error.localizedDescription)
        } catch {
            return encodeError(tool: toolName, error: "lookup_failed", detail: error.localizedDescription)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let payload = data.isEmpty ? Data("{}".utf8) : data
        return try decoder.decode(type, from: payload)
    }

    private func encodeError(tool: String, error: String, detail: String) -> Data {
        (try? encoder.encode(CopilotToolErrorPayload(error: error, tool: tool, detail: detail)))
            ?? Data("{\"error\":\"encoding_failed\"}".utf8)
    }

    private static func coordProp(_ desc: String) -> GeminiSchemaProperty {
        GeminiSchemaProperty(
            type: "OBJECT", description: desc,
            properties: ["latitude": .init(type: "NUMBER"), "longitude": .init(type: "NUMBER")],
            required: ["latitude", "longitude"]
        )
    }

    private static let stopArrayProp = GeminiSchemaProperty(
        type: "ARRAY", description: "Ordered trip stops",
        items: .object(properties: [
            "title": .init(type: "STRING"),
            "coordinate": coordProp("Stop coordinate"),
            "deadline": .init(type: "STRING", description: "ISO-8601 deadline"),
            "dwellSeconds": .init(type: "NUMBER"),
            "preferredRackID": .init(type: "STRING")
        ], required: ["title", "coordinate"])
    )

    static let allDeclarations: [GeminiFunctionDeclaration] = [
        .init(name: CopilotToolName.getScooterStatus.rawValue, description: "Read current or last-known scooter telemetry, lock state, and plug-in status.", parameters: .init(properties: [:], required: [])),
        .init(name: CopilotToolName.getPersonalizedRange.rawValue, description: "Compute personalized optimistic, realistic, and conservative range bands.", parameters: .init(properties: ["mode": .init(type: "STRING", enum: ["eco", "drive", "sport"]), "reserve_pct": .init(type: "NUMBER")], required: [])),
        .init(name: CopilotToolName.searchDestinations.rawValue, description: "Search destinations via Pro/Essentials Places fields, filtering visited venues and checking reachability.", parameters: .init(properties: ["query": .init(type: "STRING"), "category": .init(type: "STRING"), "exclude_visited": .init(type: "BOOLEAN"), "max_price": .init(type: "INTEGER")], required: ["query"])),
        .init(name: CopilotToolName.getDestinationDetails.rawValue, description: "Fetch cached or Enterprise-tier details for a place_id.", parameters: .init(properties: ["place_id": .init(type: "STRING")], required: ["place_id"])),
        .init(name: CopilotToolName.findScooterParking.rawValue, description: "Find nearby scooter racks ranked by learned walk/lock time and favorites.", parameters: .init(properties: ["coordinate": coordProp("Destination"), "prefer_favorites": .init(type: "BOOLEAN")], required: ["coordinate"])),
        .init(name: CopilotToolName.calculateRoutes.rawValue, description: "Compute scooter-legal routes between origin and destination.", parameters: .init(properties: ["origin": coordProp("Origin"), "destination": coordProp("Destination"), "optimization": .init(type: "STRING", enum: ["fastest", "least_energy", "preferred"])], required: ["origin", "destination"])),
        .init(name: CopilotToolName.estimateTripMetrics.rawValue, description: "Estimate arrival time, Wh drain, and arrival SoC% for a route_id.", parameters: .init(properties: ["route_id": .init(type: "STRING"), "departure_time": .init(type: "STRING"), "mode": .init(type: "STRING", enum: ["eco", "drive", "sport"])], required: ["route_id"])),
        .init(name: CopilotToolName.evaluateMultiStopFeasibility.rawValue, description: "Verify battery reserve and deadline feasibility across stops.", parameters: .init(properties: ["stops": stopArrayProp, "start_soc": .init(type: "NUMBER"), "min_reserve": .init(type: "NUMBER")], required: ["stops"])),
        .init(name: CopilotToolName.getDatebookSchedule.rawValue, description: "Read synced Datebook events and tasks within a date range.", parameters: .init(properties: ["start_date": .init(type: "STRING"), "end_date": .init(type: "STRING")], required: ["start_date", "end_date"])),
        .init(name: CopilotToolName.searchLocationMemory.rawValue, description: "Search local TripRecord history for visited places.", parameters: .init(properties: ["query": .init(type: "STRING"), "time_window": .init(type: "STRING", enum: ["7d", "30d", "90d", "all"])], required: ["query"])),
        .init(name: CopilotToolName.getRiderPreferences.rawValue, description: "Read learned trade-off weights, adaptive reserve, and routines.", parameters: .init(properties: [:], required: [])),
        .init(name: CopilotToolName.findCrossDayErrandMatches.rawValue, description: "Find lowest-Wh pairings for pending errands across upcoming days.", parameters: .init(properties: ["days_ahead": .init(type: "INTEGER")], required: [])),
        .init(name: CopilotToolName.explainRecommendation.rawValue, description: "Explain deterministic factors behind a recommendation_id.", parameters: .init(properties: ["recommendation_id": .init(type: "STRING")], required: ["recommendation_id"])),
        .init(name: CopilotToolName.proposeItinerary.rawValue, description: "Build and attach a ProposedItineraryCard for user confirmation.", parameters: .init(properties: ["stops": stopArrayProp, "template_name": .init(type: "STRING")], required: ["stops"])),
        .init(name: CopilotToolName.getCurrentLocation.rawValue, description: "Read the rider's current location from the phone.", parameters: .init(properties: [:], required: [])),
        .init(name: CopilotToolName.requestScooterWake.rawValue, description: "Offer the rider a button that connects to and powers on the scooter. Use when an answer needs a live reading.", parameters: .init(properties: [:], required: []))
    ]
}
