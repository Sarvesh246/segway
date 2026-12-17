# Phase 8 · AI Mobility Copilot Contract (Features 23, 25, 27)

**Status:** Proposed Swift 6 interfaces, Gemini REST schemas, and Places (New) quota strategy.  
**Scope:** Features 23 (AI Mobility Copilot), 25 (Destination Discovery), and 27 (Grounded Tool-Calling Orchestration).  
**Path & Size Rule:** All paths below are relative to `E3Cockpit/`. Every production and test Swift file MUST have **at most 249 physical lines**, with **zero circular dependencies**.

---

## 1. Architecture & Acyclic Dependency Graph

```
Models/ (ScooterTelemetry, DataProvenance, TripPlanModels, DatebookModels, IntelligenceProfile, TripRecord, ParkingSpot, UIContracts)
   ▲
   │
Navigation/ & Intelligence/ & Integrations/
   ▲
   │
Copilot/
   ├── GeminiAPIClient.swift             (Google AI Studio REST client, Keychain API key, configurable modelID)
   ├── CopilotToolRegistry.swift         (14 deterministic tool schemas, Codable I/O structs, engine dispatch)
   ├── DestinationDiscoveryService.swift   (Tiered Places (New) Pro/Essentials -> local filter -> Enterprise <= 5 + cache)
   ├── CopilotOrchestrator.swift         (Multi-turn function-calling loop, stationary lock, ProposedItineraryCard binding)
   └── CrossDayErrandOptimizer.swift     (Existing cross-day errand pairing engine)
```

### Configuration & Credentials
- **API Key:** Stored in `KeychainCredentialStore` under `CredentialKey.geminiAPIKey` (`"api.geminiAIStudio"`). Never logged or serialized.
- **Model ID:** Configurable string stored in local `Settings` (`@AppStorage("copilot.geminiModelID")`, default `"gemini-2.5-flash"`).
- **Endpoint:** `https://generativelanguage.googleapis.com/v1beta/models/{modelID}:generateContent` (`x-goog-api-key` header).
- **Stationary Lock:** Copilot browsing and `propose_itinerary` dispatch are disabled whenever `speedMPH > 0`.

---

## 2. Strict Grounded System Instruction

`GeminiAPIClient` MUST send the following `systemInstruction` on every `generateContent` request:

```text
You are E3Cockpit Mobility Copilot for a Segway Ninebot E3 Pro rider.
STRICT GROUNDING RULES:
1. NEVER invent, estimate, or extrapolate travel times, distances, energy (Wh), battery percentages (SoC), range miles, rack availability, opening hours, or trip feasibility. Every numeric figure and feasibility claim MUST come verbatim from a tool response in this conversation.
2. ALWAYS preserve and surface data provenance explicitly:
   - If a value is `.stale(lastMeasured:)`, state "Last known (as of <timestamp>)" and warn that live telemetry is offline.
   - If a value is `.estimated(confidence:, sampleCount:)`, state "Estimated" (and note low confidence if confidence < 0.5).
   - If a value is `.unavailable(reason:)`, state that it is unavailable and quote the reason; do NOT substitute a guess.
3. NEVER claim a multi-stop route is feasible unless `evaluate_multi_stop_feasibility` or `propose_itinerary` returned `status == "feasible"`.
4. Use `propose_itinerary` to present an actionable itinerary card for user confirmation; never auto-start navigation.
```

---

## 3. Swift Module Contracts

### 3.1 `Copilot/GeminiAPIClient.swift`

```swift
struct GeminiFunctionDeclaration: Codable, Equatable, Sendable {
    let name: String
    let description: String
    let parameters: JSONSchemaObject
}

struct GeminiFunctionCall: Codable, Equatable, Sendable {
    let name: String
    let args: [String: JSONValue]
}

struct GeminiFunctionResponse: Codable, Equatable, Sendable {
    let name: String
    let response: [String: JSONValue]
}

actor GeminiAPIClient {
    init(
        credentials: KeychainCredentialStore = .shared,
        modelID: String = "gemini-2.5-flash",
        transport: any CopilotHTTPTransport = URLSessionCopilotTransport()
    )
    func setModelID(_ modelID: String)
    func generateContent(
        messages: [GeminiContent],
        systemInstruction: String,
        tools: [GeminiFunctionDeclaration]
    ) async throws -> GeminiTurnResult
}
```

### 3.2 `Copilot/CopilotToolRegistry.swift`

Dispatches all 14 deterministic tools against shared `E3Cockpit` engines (`CockpitRide`, `EnergyPredictor`, `DestinationDiscoveryService`, `ParkingRepository`, `ScooterRouter`, `MultiStopPlanner`, `DatebookSyncService`, `CrossDayErrandOptimizer`, `IntelligenceCoordinator`, `ModelContext`).

```swift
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
}
```

#### Strongly Typed Swift `Codable` Request & Response Structs

```swift
struct EmptyToolArgs: Codable, Equatable, Sendable {}

struct CoordinateDTO: Codable, Equatable, Sendable {
    let latitude: Double
    let longitude: Double
}

struct ProvenancedDTO<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    let value: Value?
    let provenance: String // "measured" | "estimated" | "stale" | "unavailable"
    let detail: String?    // timestamp, confidence/samples, or unavailable reason
}

// 1. get_scooter_status()
struct ScooterStatusResult: Codable, Equatable, Sendable {
    let connected: Bool
    let socPercent: ProvenancedDTO<Double>
    let voltage: ProvenancedDTO<Double>
    let speedMPH: ProvenancedDTO<Double>
    let rideMode: ProvenancedDTO<String>
    let isLocked: ProvenancedDTO<Bool>
    let isPluggedIn: ProvenancedDTO<Bool>
}

// 2. get_personalized_range(mode, reserve_pct)
struct PersonalizedRangeArgs: Codable, Equatable, Sendable {
    let mode: String?
    let reserve_pct: Double?
}
struct PersonalizedRangeResult: Codable, Equatable, Sendable {
    let mode: String
    let reservePercent: ProvenancedDTO<Double>
    let optimisticMiles: ProvenancedDTO<Double>
    let realisticMiles: ProvenancedDTO<Double>
    let conservativeMiles: ProvenancedDTO<Double>
}

// 3. search_destinations(query, category, exclude_visited, max_price)
struct SearchDestinationsArgs: Codable, Equatable, Sendable {
    let query: String
    let category: String?
    let exclude_visited: Bool?
    let max_price: Int?
}
struct DestinationCandidateDTO: Codable, Equatable, Sendable {
    let placeID: String
    let name: String
    let coordinate: CoordinateDTO
    let address: String?
    let categories: [String]
    let reachable: Bool
    let nearestRackID: String?
}
struct SearchDestinationsResult: Codable, Equatable, Sendable {
    let candidates: [DestinationCandidateDTO]
    let excludedVisitedCount: Int
}

// 4. get_destination_details(place_id)
struct DestinationDetailsArgs: Codable, Equatable, Sendable {
    let place_id: String
}
struct DestinationDetailsResult: Codable, Equatable, Sendable {
    let placeID: String
    let isOpenNow: Bool?
    let weekdayHours: [String]
    let rating: Double?
    let userRatingCount: Int?
    let priceLevel: Int?
    let fromCache: Bool
}

// 5. find_scooter_parking(coordinate, prefer_favorites)
struct FindScooterParkingArgs: Codable, Equatable, Sendable {
    let coordinate: CoordinateDTO
    let prefer_favorites: Bool?
}
struct ParkingOptionDTO: Codable, Equatable, Sendable {
    let spotID: String
    let name: String
    let coordinate: CoordinateDTO
    let walkSeconds: ProvenancedDTO<Double>
    let isFavorite: Bool
    let zoneRule: String
}
struct FindScooterParkingResult: Codable, Equatable, Sendable {
    let options: [ParkingOptionDTO]
}

// 6. calculate_routes(origin, destination, optimization)
struct CalculateRoutesArgs: Codable, Equatable, Sendable {
    let origin: CoordinateDTO
    let destination: CoordinateDTO
    let optimization: String? // "fastest" | "least_energy" | "preferred"
}
struct RouteOptionDTO: Codable, Equatable, Sendable {
    let routeID: String
    let distanceMiles: Double
    let durationSeconds: ProvenancedDTO<Double>
    let energyWh: ProvenancedDTO<Double>
}
struct CalculateRoutesResult: Codable, Equatable, Sendable {
    let routes: [RouteOptionDTO]
}

// 7. estimate_trip_metrics(route_id, departure_time, mode)
struct EstimateTripMetricsArgs: Codable, Equatable, Sendable {
    let route_id: String
    let departure_time: Date?
    let mode: String?
}
struct EstimateTripMetricsResult: Codable, Equatable, Sendable {
    let routeID: String
    let arrivalTime: ProvenancedDTO<Date>
    let energyWh: ProvenancedDTO<Double>
    let arrivalSoCPercent: ProvenancedDTO<Double>
}

// 8. evaluate_multi_stop_feasibility(stops, start_soc, min_reserve)
struct StopInputDTO: Codable, Equatable, Sendable {
    let title: String
    let coordinate: CoordinateDTO
    let deadline: Date?
    let dwellSeconds: Double?
    let preferredRackID: String?
}
struct EvaluateMultiStopArgs: Codable, Equatable, Sendable {
    let stops: [StopInputDTO]
    let start_soc: Double?
    let min_reserve: Double?
}
struct MultiStopFeasibilityResult: Codable, Equatable, Sendable {
    let status: String // "feasible" | "infeasible" | "undetermined"
    let departureTime: ProvenancedDTO<Date>
    let totalEnergyWh: ProvenancedDTO<Double>
    let minimumSoCPercent: ProvenancedDTO<Double>
    let failureReasons: [String]
}

// 9. get_datebook_schedule(start_date, end_date)
struct GetDatebookScheduleArgs: Codable, Equatable, Sendable {
    let start_date: Date
    let end_date: Date
}
struct DatebookScheduleResult: Codable, Equatable, Sendable {
    let events: [DatebookEvent]
    let tasks: [DatebookTask]
}

// 10. search_location_memory(query, time_window)
struct SearchLocationMemoryArgs: Codable, Equatable, Sendable {
    let query: String
    let time_window: String? // "7d" | "30d" | "90d" | "all"
}
struct LocationMemoryMatchDTO: Codable, Equatable, Sendable {
    let placeID: String
    let visitedAt: Date
    let rideID: UUID
}
struct SearchLocationMemoryResult: Codable, Equatable, Sendable {
    let matches: [LocationMemoryMatchDTO]
}

// 11. get_rider_preferences()
struct RiderPreferencesResult: Codable, Equatable, Sendable {
    let tradeOffWeights: TripTradeOffWeights
    let adaptiveReserve: AdaptiveReserveParameters
    let preferredTemplateNames: [String]
    let routineNames: [String]
}

// 12. find_cross_day_errand_matches(days_ahead)
struct FindCrossDayErrandsArgs: Codable, Equatable, Sendable {
    let days_ahead: Int?
}
struct CrossDayErrandMatchDTO: Codable, Equatable, Sendable {
    let taskTitle: String
    let day: Date
    let anchorLabel: String
    let extraWh: ProvenancedDTO<Double>
    let summaryText: String
}
struct FindCrossDayErrandsResult: Codable, Equatable, Sendable {
    let matches: [CrossDayErrandMatchDTO]
}

// 13. explain_recommendation(recommendation_id)
struct ExplainRecommendationArgs: Codable, Equatable, Sendable {
    let recommendation_id: String
}
struct ExplainRecommendationResult: Codable, Equatable, Sendable {
    let recommendationID: String
    let rationale: String
    let factors: [String]
}

// 14. propose_itinerary(stops, template_name)
struct ProposeItineraryArgs: Codable, Equatable, Sendable {
    let stops: [StopInputDTO]
    let template_name: String?
}
struct ProposeItineraryResult: Codable, Equatable, Sendable {
    let recommendationID: String
    let title: String
    let status: String
    let departureTime: ProvenancedDTO<Date>
    let totalEnergyWh: ProvenancedDTO<Double>
}
```

---

## 4. Gemini `functionDeclarations` JSON Schemas (All 14 Tools)

```json
[
  {
    "name": "get_scooter_status",
    "description": "Read current or last-known scooter telemetry, lock state, and plug-in status with provenance.",
    "parameters": { "type": "OBJECT", "properties": {}, "required": [] }
  },
  {
    "name": "get_personalized_range",
    "description": "Compute personalized optimistic, realistic, and conservative range bands using learned energy baselines.",
    "parameters": {
      "type": "OBJECT",
      "properties": {
        "mode": { "type": "STRING", "enum": ["eco", "drive", "sport"] },
        "reserve_pct": { "type": "NUMBER", "description": "Optional reserve SoC floor (0-100)." }
      },
      "required": []
    }
  },
  {
    "name": "search_destinations",
    "description": "Search destinations using Pro/Essentials Places fields, filtering visited venues and checking scooter reachability.",
    "parameters": {
      "type": "OBJECT",
      "properties": {
        "query": { "type": "STRING" },
        "category": { "type": "STRING" },
        "exclude_visited": { "type": "BOOLEAN" },
        "max_price": { "type": "INTEGER", "description": "Google price level 0..4." }
      },
      "required": ["query"]
    }
  },
  {
    "name": "get_destination_details",
    "description": "Fetch cached or Enterprise-tier opening hours, rating, and price level for a surviving place_id.",
    "parameters": {
      "type": "OBJECT",
      "properties": {
        "place_id": { "type": "STRING" }
      },
      "required": ["place_id"]
    }
  },
  {
    "name": "find_scooter_parking",
    "description": "Find nearby eligible scooter racks ranked by learned walk/lock time and building favorites.",
    "parameters": {
      "type": "OBJECT",
      "properties": {
        "coordinate": {
          "type": "OBJECT",
          "properties": {
            "latitude": { "type": "NUMBER" },
            "longitude": { "type": "NUMBER" }
          },
          "required": ["latitude", "longitude"]
        },
        "prefer_favorites": { "type": "BOOLEAN" }
      },
      "required": ["coordinate"]
    }
  },
  {
    "name": "calculate_routes",
    "description": "Compute scooter-legal routes between origin and destination.",
    "parameters": {
      "type": "OBJECT",
      "properties": {
        "origin": {
          "type": "OBJECT",
          "properties": { "latitude": { "type": "NUMBER" }, "longitude": { "type": "NUMBER" } },
          "required": ["latitude", "longitude"]
        },
        "destination": {
          "type": "OBJECT",
          "properties": { "latitude": { "type": "NUMBER" }, "longitude": { "type": "NUMBER" } },
          "required": ["latitude", "longitude"]
        },
        "optimization": { "type": "STRING", "enum": ["fastest", "least_energy", "preferred"] }
      },
      "required": ["origin", "destination"]
    }
  },
  {
    "name": "estimate_trip_metrics",
    "description": "Estimate arrival time, Wh drain, and arrival SoC% for a calculated route.",
    "parameters": {
      "type": "OBJECT",
      "properties": {
        "route_id": { "type": "STRING" },
        "departure_time": { "type": "STRING", "description": "ISO-8601 timestamp." },
        "mode": { "type": "STRING", "enum": ["eco", "drive", "sport"] }
      },
      "required": ["route_id"]
    }
  },
  {
    "name": "evaluate_multi_stop_feasibility",
    "description": "Verify battery reserve and deadline feasibility across an ordered multi-stop itinerary.",
    "parameters": {
      "type": "OBJECT",
      "properties": {
        "stops": {
          "type": "ARRAY",
          "items": {
            "type": "OBJECT",
            "properties": {
              "title": { "type": "STRING" },
              "coordinate": {
                "type": "OBJECT",
                "properties": { "latitude": { "type": "NUMBER" }, "longitude": { "type": "NUMBER" } },
                "required": ["latitude", "longitude"]
              },
              "deadline": { "type": "STRING" },
              "dwellSeconds": { "type": "NUMBER" },
              "preferredRackID": { "type": "STRING" }
            },
            "required": ["title", "coordinate"]
          }
        },
        "start_soc": { "type": "NUMBER" },
        "min_reserve": { "type": "NUMBER" }
      },
      "required": ["stops"]
    }
  },
  {
    "name": "get_datebook_schedule",
    "description": "Read synced Datebook events and pending tasks within a date range.",
    "parameters": {
      "type": "OBJECT",
      "properties": {
        "start_date": { "type": "STRING", "description": "ISO-8601 timestamp." },
        "end_date": { "type": "STRING", "description": "ISO-8601 timestamp." }
      },
      "required": ["start_date", "end_date"]
    }
  },
  {
    "name": "search_location_memory",
    "description": "Search local TripRecord history for previously visited places.",
    "parameters": {
      "type": "OBJECT",
      "properties": {
        "query": { "type": "STRING" },
        "time_window": { "type": "STRING", "enum": ["7d", "30d", "90d", "all"] }
      },
      "required": ["query"]
    }
  },
  {
    "name": "get_rider_preferences",
    "description": "Read learned trade-off weights, adaptive reserve settings, preferred templates, and routines.",
    "parameters": { "type": "OBJECT", "properties": {}, "required": [] }
  },
  {
    "name": "find_cross_day_errand_matches",
    "description": "Identify lowest-Wh pairings for pending errands across upcoming scheduled days.",
    "parameters": {
      "type": "OBJECT",
      "properties": {
        "days_ahead": { "type": "INTEGER" }
      },
      "required": []
    }
  },
  {
    "name": "explain_recommendation",
    "description": "Return deterministic factors behind a previously generated recommendation or itinerary.",
    "parameters": {
      "type": "OBJECT",
      "properties": {
        "recommendation_id": { "type": "STRING" }
      },
      "required": ["recommendation_id"]
    }
  },
  {
    "name": "propose_itinerary",
    "description": "Build and attach a ProposedItineraryCard for user confirmation; never auto-starts navigation.",
    "parameters": {
      "type": "OBJECT",
      "properties": {
        "stops": {
          "type": "ARRAY",
          "items": {
            "type": "OBJECT",
            "properties": {
              "title": { "type": "STRING" },
              "coordinate": {
                "type": "OBJECT",
                "properties": { "latitude": { "type": "NUMBER" }, "longitude": { "type": "NUMBER" } },
                "required": ["latitude", "longitude"]
              },
              "deadline": { "type": "STRING" },
              "dwellSeconds": { "type": "NUMBER" },
              "preferredRackID": { "type": "STRING" }
            },
            "required": ["title", "coordinate"]
          }
        },
        "template_name": { "type": "STRING" }
      },
      "required": ["stops"]
    }
  }
]
```

---

## 5. Tiered Google Places (New) Quota Strategy (`DestinationDiscoveryService.swift`)

To stay strictly within the Google Places (New) free tier (1,000 Enterprise calls/month):

1. **Stage 1 · Text Search (Pro / Essentials SKU only):**
   - `POST https://places.googleapis.com/v1/places:searchText`
   - `X-Goog-FieldMask`: `places.id,places.displayName,places.location,places.types,places.formattedAddress`
   - **Never** request `regularOpeningHours`, `rating`, `userRatingCount`, or `priceLevel` in Stage 1.
2. **Stage 2 · Local Exclusion & Feasibility Filter (Zero network cost):**
   - Exclude any `place_id` present in `TripRecord.visitedPlaceIDs` when `exclude_visited == true`.
   - Verify local rack availability via `ParkingRepository.recommendRacks(near:)` and battery reachability via `EnergyPredictor` / `ReachabilityEngine`.
   - Rank surviving candidates by distance + rack proximity and retain **at most the top 5** (`maxEnterpriseCandidates = 5`, target 3–5).
3. **Stage 3 · Enterprise Details + Indefinite `place_id` Cache:**
   - Check local cache (`CachedPlaceDetails` keyed by `place_id`) first; cache entries persist indefinitely so repeat queries consume 0 Enterprise quota.
   - Only for cache-missing survivors (up to 5) AND only while `monthlyEnterpriseCount < 1_000`:
     - `GET https://places.googleapis.com/v1/places/{place_id}`
     - `X-Goog-FieldMask`: `id,regularOpeningHours,rating,userRatingCount,priceLevel`
   - If the monthly cap (`1_000`) is reached, return Stage 1/2 results with `isOpenNow = nil` and an explicit `.unavailable(reason: "Monthly Enterprise Places quota reached")` note.

---

## 6. Acceptance Criteria

1. Every Swift file in `E3Cockpit/Copilot/` and `E3CockpitTests/` is **$\le 249$ physical lines**.
2. All 14 `CopilotToolName` cases have matching `GeminiFunctionDeclaration` schemas and `Codable` `Sendable` DTOs.
3. Zero fabricated numbers: unit tests verify `.stale` / `.unavailable` inputs are preserved verbatim in tool outputs.
4. `DestinationDiscoveryService` unit tests verify Stage 1 omits Enterprise fields, visited venues are filtered locally, Stage 3 fetches at most 5 uncached `place_id`s, and cached `place_id`s make zero repeat network calls.
