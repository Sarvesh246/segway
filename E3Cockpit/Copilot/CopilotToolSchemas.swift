import Foundation

enum CopilotToolName: String, CaseIterable, Codable, Sendable {
    case getScooterStatus = "get_scooter_status"
    case getPersonalizedRange = "get_personalized_range"
    case searchDestinations = "search_destinations"
    case getDestinationDetails = "get_destination_details"
    case findScooterParking = "find_scooter_parking"
    case calculateRoutes = "calculate_routes"
    case estimateTripMetrics = "estimate_trip_metrics"
    case evaluateMultiStopFeasibility = "evaluate_multi_stop_feasibility"
    case getDatebookSchedule = "get_datebook_schedule"
    case searchLocationMemory = "search_location_memory"
    case getRiderPreferences = "get_rider_preferences"
    case findCrossDayErrandMatches = "find_cross_day_errand_matches"
    case explainRecommendation = "explain_recommendation"
    case proposeItinerary = "propose_itinerary"
    case getCurrentLocation = "get_current_location"
    case requestScooterWake = "request_scooter_wake"
    case getScooterReport = "get_scooter_report"
    case controlScooter = "control_scooter"
    case openScreen = "open_screen"
    case navigateTo = "navigate_to"
    case getRideHistory = "get_ride_history"
}

struct GeminiSchemaProperty: Codable, Equatable, Sendable {
    let type: String
    var description: String? = nil
    var `enum`: [String]? = nil
    var items: GeminiSchemaItems? = nil
    /// OBJECT fields describe their members here; `items` is only valid on arrays.
    var properties: [String: GeminiSchemaProperty]? = nil
    var required: [String]? = nil
}

indirect enum GeminiSchemaItems: Codable, Equatable, Sendable {
    case primitive(type: String)
    case object(properties: [String: GeminiSchemaProperty], required: [String])

    private enum CodingKeys: String, CodingKey { case type, properties, required }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .primitive(let type):
            try c.encode(type, forKey: .type)
        case .object(let props, let req):
            try c.encode("OBJECT", forKey: .type)
            try c.encode(props, forKey: .properties)
            try c.encode(req, forKey: .required)
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let t = try c.decode(String.self, forKey: .type)
        if t == "OBJECT", let props = try c.decodeIfPresent([String: GeminiSchemaProperty].self, forKey: .properties) {
            self = .object(properties: props, required: (try? c.decode([String].self, forKey: .required)) ?? [])
        } else {
            self = .primitive(type: t)
        }
    }
}

struct GeminiParametersSchema: Codable, Equatable, Sendable {
    private(set) var type: String = "OBJECT"
    let properties: [String: GeminiSchemaProperty]
    let required: [String]
}

struct GeminiFunctionDeclaration: Codable, Equatable, Sendable {
    let name: String
    let description: String
    let parameters: GeminiParametersSchema
}

struct CopilotToolErrorPayload: Codable, Equatable, Sendable {
    let error: String
    let tool: String
    let detail: String
}

struct ProvenancedDTO<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    let value: Value?
    let provenance: String
    let measuredAt: Date?
    let confidence: Double?
    let sampleCount: Int?
    let staleWarning: String?
    let unavailableReason: String?

    init(from reading: P3<Value>) {
        self.value = reading.value
        switch reading.provenance {
        case .measured(let at):
            self.provenance = "measured"; self.measuredAt = at
            self.confidence = 1.0; self.sampleCount = nil; self.staleWarning = nil; self.unavailableReason = nil
        case .estimated(let conf, let count):
            self.provenance = "estimated"; self.measuredAt = nil
            self.confidence = conf; self.sampleCount = count; self.staleWarning = nil; self.unavailableReason = nil
        case .stale(let lastMeasured):
            self.provenance = "stale"; self.measuredAt = lastMeasured
            self.confidence = nil; self.sampleCount = nil
            self.staleWarning = "Live scooter telemetry offline; last measured at \(lastMeasured.formatted(date: .abbreviated, time: .shortened))."
            self.unavailableReason = nil
        case .unavailable(let reason):
            self.provenance = "unavailable"; self.measuredAt = nil
            self.confidence = nil; self.sampleCount = nil; self.staleWarning = nil; self.unavailableReason = reason
        }
    }
}

struct CoordinateDTO: Codable, Equatable, Sendable { let latitude: Double; let longitude: Double }
struct EmptyToolArgs: Codable, Equatable, Sendable {}
struct WakeRequestResult: Codable, Equatable, Sendable { let buttonShown: Bool; let note: String }

struct ScooterStatusResult: Codable, Equatable, Sendable {
    let connected: Bool
    let socPercent: ProvenancedDTO<Double>; let voltage: ProvenancedDTO<Double>
    let speedMPH: ProvenancedDTO<Double>; let rideMode: ProvenancedDTO<String>
    let isLocked: ProvenancedDTO<Bool>; let isPluggedIn: ProvenancedDTO<Bool>
}

struct PersonalizedRangeArgs: Codable, Equatable, Sendable { let mode: String?; let reserve_pct: Double? }
struct PersonalizedRangeResult: Codable, Equatable, Sendable {
    let mode: String; let reservePercent: ProvenancedDTO<Double>
    let optimisticMiles: ProvenancedDTO<Double>; let realisticMiles: ProvenancedDTO<Double>; let conservativeMiles: ProvenancedDTO<Double>
}

struct SearchDestinationsArgs: Codable, Equatable, Sendable {
    let query: String; let category: String?; let exclude_visited: Bool?; let max_price: Int?
}
struct DestinationCandidateDTO: Codable, Equatable, Sendable {
    let placeID: String; let name: String; let coordinate: CoordinateDTO
    let categories: [String]; let reachable: Bool?; let nearestRackID: String?
    var distanceMiles: Double? = nil
}
struct SearchDestinationsResult: Codable, Equatable, Sendable { let candidates: [DestinationCandidateDTO]; let excludedVisitedCount: Int }

struct DestinationDetailsArgs: Codable, Equatable, Sendable { let place_id: String }
struct DestinationDetailsResult: Codable, Equatable, Sendable {
    let placeID: String; let isOpenNow: Bool?; let weekdayHours: [String]
    let rating: Double?; let userRatingCount: Int?; let priceLevel: Int?; let fromCache: Bool; let note: String?
}

struct FindScooterParkingArgs: Codable, Equatable, Sendable { let coordinate: CoordinateDTO; let prefer_favorites: Bool? }
struct ParkingOptionDTO: Codable, Equatable, Sendable {
    let spotID: String; let name: String; let coordinate: CoordinateDTO
    let walkSeconds: ProvenancedDTO<Double>; let isFavorite: Bool; let zoneRule: String
}
struct FindScooterParkingResult: Codable, Equatable, Sendable { let options: [ParkingOptionDTO] }

struct CalculateRoutesArgs: Codable, Equatable, Sendable {
    let origin: CoordinateDTO; let destination: CoordinateDTO; let optimization: String?
}
struct RouteOptionDTO: Codable, Equatable, Sendable {
    let routeID: String; let distanceMiles: Double
    let durationSeconds: ProvenancedDTO<Double>; let energyWh: ProvenancedDTO<Double>
}
struct CalculateRoutesResult: Codable, Equatable, Sendable { let routes: [RouteOptionDTO] }

struct EstimateTripMetricsArgs: Codable, Equatable, Sendable {
    let route_id: String; let departure_time: Date?; let mode: String?
}
struct EstimateTripMetricsResult: Codable, Equatable, Sendable {
    let routeID: String; let arrivalTime: ProvenancedDTO<Date>
    let energyWh: ProvenancedDTO<Double>; let arrivalSoCPercent: ProvenancedDTO<Double>
}

struct StopInputDTO: Codable, Equatable, Sendable {
    let title: String; let coordinate: CoordinateDTO
    let deadline: Date?; let dwellSeconds: Double?; let preferredRackID: String?
}
struct EvaluateMultiStopArgs: Codable, Equatable, Sendable {
    let stops: [StopInputDTO]; let start_soc: Double?; let min_reserve: Double?
}
struct MultiStopFeasibilityResult: Codable, Equatable, Sendable {
    let status: String; let departureTime: ProvenancedDTO<Date>
    let totalEnergyWh: ProvenancedDTO<Double>; let minimumSoCPercent: ProvenancedDTO<Double>; let failureReasons: [String]
}

struct GetDatebookScheduleArgs: Codable, Equatable, Sendable { let start_date: Date; let end_date: Date }
struct DatebookScheduleResult: Codable, Equatable, Sendable {
    let events: [DatebookEvent]; let tasks: [DatebookTask]
    var note: String? = nil
}

struct SearchLocationMemoryArgs: Codable, Equatable, Sendable { let query: String; let time_window: String? }
struct LocationMemoryMatchDTO: Codable, Equatable, Sendable { let placeID: String; let visitedAt: Date; let rideID: UUID }
struct SearchLocationMemoryResult: Codable, Equatable, Sendable { let matches: [LocationMemoryMatchDTO] }

struct RiderPreferencesResult: Codable, Equatable, Sendable {
    let tradeOffWeights: TripTradeOffWeights; let adaptiveReserve: AdaptiveReserveParameters
    let preferredTemplateNames: [String]; let routineNames: [String]
}

struct FindCrossDayErrandsArgs: Codable, Equatable, Sendable { let days_ahead: Int? }
struct CrossDayErrandMatchDTO: Codable, Equatable, Sendable {
    let taskTitle: String; let day: Date; let anchorLabel: String
    let extraWh: ProvenancedDTO<Double>; let summaryText: String
}
struct FindCrossDayErrandsResult: Codable, Equatable, Sendable { let matches: [CrossDayErrandMatchDTO] }

struct ExplainRecommendationArgs: Codable, Equatable, Sendable { let recommendation_id: String }
struct ExplainRecommendationResult: Codable, Equatable, Sendable {
    let recommendationID: String; let rationale: String; let factors: [String]
}

struct ProposeItineraryArgs: Codable, Equatable, Sendable { let stops: [StopInputDTO]; let template_name: String? }
struct ProposeItineraryResult: Codable, Equatable, Sendable {
    let recommendationID: String; let title: String; let status: String
    let departureTime: ProvenancedDTO<Date>; let totalEnergyWh: ProvenancedDTO<Double>
}
