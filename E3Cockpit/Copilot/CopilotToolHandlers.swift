import Foundation
import SwiftData

enum CopilotDataError: LocalizedError {
    case locationUnavailable

    var errorDescription: String? { "Current location is unavailable." }
}

@MainActor
final class CopilotToolHandlers {
    struct CachedRoute {
        let origin: GeoCoordinate
        let destination: GeoCoordinate
        let distanceMiles: Double
        let mode: RideMode
    }

    let ride: CockpitRide
    let modelContext: ModelContext?
    let intelligence: IntelligenceCoordinator?
    let placesClient: any DetourPlacesProviding
    let datebookSync: DatebookSyncService?
    let errandOptimizer = CrossDayErrandOptimizer()
    let planner = MultiStopPlanner()
    let etaModel = PersonalETAModel()

    var cachedRoutes: [String: CachedRoute] = [:]
    var cachedPlaceDetails: [String: DestinationDetailsResult] = [:]
    var explanations: [String: ExplainRecommendationResult] = [:]
    var lastProposedItinerary: ProposedItineraryCard?
    /// Set when this turn needed a reading the scooter could only give while on.
    var wantsWake = false
    var locationProblem: String?
    /// Result cards collected for the reply being written.
    var cards: [CopilotAttachment] = []
    var currentQuery = ""
    /// What this turn was about, and whether other people's text has entered the chat.
    var topics: [String] = []
    var readOutsideText = false
    var habits = CopilotHabitStore()
    let location: (any TripPositioning)?
    private let calendar: (any TripSourcing)?

    init(
        ride: CockpitRide,
        modelContext: ModelContext? = nil,
        intelligence: IntelligenceCoordinator? = nil,
        placesClient: any DetourPlacesProviding = GoogleDetourPlacesClient(),
        datebookSync: DatebookSyncService? = nil,
        location: (any TripPositioning)? = nil,
        calendar: (any TripSourcing)? = nil
    ) {
        self.ride = ride
        self.modelContext = modelContext
        self.intelligence = intelligence
        self.placesClient = placesClient
        self.datebookSync = datebookSync
        self.location = location
        self.calendar = calendar
    }

    func beginTurn(query: String = "") {
        lastProposedItinerary = nil
        wantsWake = false
        locationProblem = nil
        cards = []
        topics = []
        currentQuery = query
    }

    /// Falls back to the phone's own Calendar and Reminders when no Datebook service is attached.
    func getSchedule(_ args: GetDatebookScheduleArgs) async throws -> DatebookScheduleResult {
        guard datebookSync == nil, let calendar else { return getDatebookSchedule(args) }
        let now = Date()
        let events = try await calendar.classes(now: now).filter {
            guard let start = $0.start.value else { return false }
            return start >= args.start_date && start <= args.end_date
        }
        let tasks = try await calendar.errands(now: now)
        return DatebookScheduleResult(events: events, tasks: tasks,
                                      note: "Events cover the rest of today; reminders cover this week.")
    }

    func getScooterStatus() -> ScooterStatusResult {
        let t = ride.data.telemetry
        let plugged = ride.data.charging?.pluggedIn.displayed(connected: ride.data.connected)
            ?? .unavailable(reason: "Charger status unavailable")
        return ScooterStatusResult(
            connected: ride.data.connected,
            socPercent: ProvenancedDTO(from: t.stateOfChargePercent.displayed(connected: ride.data.connected)),
            voltage: ProvenancedDTO(from: t.batteryVoltage.displayed(connected: ride.data.connected)),
            speedMPH: ProvenancedDTO(from: t.speedMPH.displayed(connected: ride.data.connected)),
            rideMode: ProvenancedDTO(from: t.rideMode.displayed(connected: ride.data.connected).map(\.rawValue)),
            isLocked: ProvenancedDTO(from: t.isLocked.displayed(connected: ride.data.connected)),
            isPluggedIn: ProvenancedDTO(from: plugged)
        )
    }

    func getPersonalizedRange(_ args: PersonalizedRangeArgs) -> PersonalizedRangeResult {
        let snap = currentSnapshot()
        let modeValue: P3<RideMode> = if let raw = args.mode, let parsed = RideMode(rawValue: raw) {
            .estimated(parsed, confidence: 1, sampleCount: 0)
        } else {
            ride.data.telemetry.rideMode.displayed(connected: ride.data.connected)
        }
        let reserve: P3<Double> = args.reserve_pct.map { .estimated($0, confidence: 1, sampleCount: 0) }
            ?? snap.adaptiveReservePercent
        let soc = ride.data.telemetry.stateOfChargePercent.displayed(connected: ride.data.connected)
        let capacity = EnergyPredictor.resolvedCapacityWh(learned: snap.usableCapacityWh)
        let whPerMile = modeValue.value.map { snap.baselines[$0] } ?? .unavailable(reason: "Ride mode unavailable")
        let bands = EnergyPredictor.rangeBands(
            charge: soc, reserve: reserve, capacity: capacity, whPerMile: whPerMile, mode: modeValue
        )
        return PersonalizedRangeResult(
            mode: modeValue.value?.rawValue ?? "unavailable",
            reservePercent: ProvenancedDTO(from: reserve),
            optimisticMiles: ProvenancedDTO(from: bands.map(\.optimistic)),
            realisticMiles: ProvenancedDTO(from: bands.map(\.realistic)),
            conservativeMiles: ProvenancedDTO(from: bands.map(\.conservative))
        )
    }

    func searchDestinations(_ args: SearchDestinationsArgs) async throws -> SearchDestinationsResult {
        guard let center = await currentOrigin() else { throw CopilotDataError.locationUnavailable }
        let category = DetourCategory.allCases.first { $0.rawValue.caseInsensitiveCompare(args.category ?? "") == .orderedSame } ?? .food
        let places = try await placesClient.search(query: DetourQuery(category: category, textQuery: args.query), near: center)
        let visited = Set(((try? modelContext?.fetch(FetchDescriptor<TripRecord>())) ?? []).flatMap(\.visitedPlaceIDs))
        let excludeVisited = args.exclude_visited ?? true
        var excludedCount = 0
        let repo = modelContext.map { ParkingRepository(container: $0.container) }
        // Without a battery reading, reachability is unknown rather than assumed.
        let rangeMiles = getPersonalizedRange(PersonalizedRangeArgs(mode: nil, reserve_pct: nil)).realisticMiles.value

        if rangeMiles == nil { wantsWake = true }

        var candidates: [DestinationCandidateDTO] = []
        for place in places {
            if excludeVisited && visited.contains(place.id) { excludedCount += 1; continue }
            let distMiles = center.distance(to: place.coordinate) / EnergyPredictor.metersPerMile
            let rackID = (try? repo?.recommendRacks(near: place.coordinate))?.first?.spot.id
            candidates.append(DestinationCandidateDTO(
                placeID: place.id, name: place.name,
                coordinate: CoordinateDTO(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude),
                categories: place.types, reachable: rangeMiles.map { distMiles * 2 <= $0 }, nearestRackID: rackID,
                distanceMiles: (distMiles * 10).rounded() / 10
            ))
        }
        return SearchDestinationsResult(candidates: Array(candidates.prefix(8)), excludedVisitedCount: excludedCount)
    }

    func getDestinationDetails(_ args: DestinationDetailsArgs) -> DestinationDetailsResult {
        if let cached = cachedPlaceDetails[args.place_id] { return cached }
        return DestinationDetailsResult(
            placeID: args.place_id, isOpenNow: nil, weekdayHours: [],
            rating: nil, userRatingCount: nil, priceLevel: nil, fromCache: false,
            note: "Enterprise Place Details unavailable offline or uncached for \(args.place_id)."
        )
    }

    func findScooterParking(_ args: FindScooterParkingArgs) throws -> FindScooterParkingResult {
        guard let modelContext else { return FindScooterParkingResult(options: []) }
        let coord = GeoCoordinate(latitude: args.coordinate.latitude, longitude: args.coordinate.longitude)
        let recs = try ParkingRepository(container: modelContext.container).recommendRacks(near: coord, preferFavorites: args.prefer_favorites ?? true)
        return FindScooterParkingResult(options: recs.prefix(5).map { rec in
            ParkingOptionDTO(
                spotID: rec.spot.id, name: rec.spot.name ?? rec.spot.id,
                coordinate: CoordinateDTO(latitude: rec.spot.coordinate.latitude, longitude: rec.spot.coordinate.longitude),
                walkSeconds: ProvenancedDTO(from: rec.walkDuration),
                isFavorite: rec.isBuildingFavorite, zoneRule: rec.spot.zoneRule.rawValue
            )
        })
    }

    func currentSnapshot(at date: Date = Date()) -> LearningSnapshot {
        if let intelligence { return intelligence.snapshot(at: date) }
        // Read learned values once a profile exists, without creating an empty one.
        if let modelContext, let profile = (try? modelContext.fetch(FetchDescriptor<IntelligenceProfile>()))?.first {
            return IntelligenceCoordinator(profile: profile, modelContext: modelContext).snapshot(at: date)
        }
        return LearningSnapshot(
            capturedAt: date, baselines: EnergyBaselines(),
            usableCapacityWh: .estimated(340, confidence: 0, sampleCount: 0),
            adaptiveReservePercent: ride.data.reserve,
            prepOverhead: .estimated(120, confidence: 0, sampleCount: 0),
            exitOverhead: .estimated(60, confidence: 0, sampleCount: 0),
            tradeOffWeights: TripTradeOffWeights(), seasonalBins: [], segmentIndex: [:],
            modeSpeeds: [:], etaBiasSeconds: PersonalETAModel.priorBias()
        )
    }
}
