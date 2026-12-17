import Foundation
import SwiftData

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

    init(
        ride: CockpitRide,
        modelContext: ModelContext? = nil,
        intelligence: IntelligenceCoordinator? = nil,
        placesClient: any DetourPlacesProviding = GoogleDetourPlacesClient(),
        datebookSync: DatebookSyncService? = nil
    ) {
        self.ride = ride
        self.modelContext = modelContext
        self.intelligence = intelligence
        self.placesClient = placesClient
        self.datebookSync = datebookSync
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
        let mode = args.mode.flatMap(RideMode.init(rawValue:)) ?? ride.data.telemetry.rideMode.value ?? .drive
        let snap = currentSnapshot()
        let reserveVal = args.reserve_pct ?? snap.adaptiveReservePercent.value ?? ride.data.reserve.value ?? 10.0
        let reserve = P3<Double>.estimated(reserveVal, confidence: 0.7, sampleCount: 1)
        let soc = ride.data.telemetry.stateOfChargePercent.displayed(connected: ride.data.connected)
        let capacityWh = snap.usableCapacityWh.value ?? EnergyPredictor.priorCapacityWh
        let whPerMile = snap.baselines[mode].value ?? 15.0
        guard let charge = soc.value else {
            let unavail = ProvenancedDTO<Double>(from: .unavailable(reason: "Battery SoC unavailable"))
            return PersonalizedRangeResult(mode: mode.rawValue, reservePercent: ProvenancedDTO(from: reserve),
                                           optimisticMiles: unavail, realisticMiles: unavail, conservativeMiles: unavail)
        }
        let usable = max(0, (charge - reserveVal) / 100.0 * capacityWh)
        let realistic = usable / max(1, whPerMile)
        let makeBand: (Double) -> P3<Double> = { val in
            if case .stale(let date) = soc.provenance { return .stale(val, lastMeasured: date) }
            return .estimated(val, confidence: 0.75, sampleCount: 1)
        }
        return PersonalizedRangeResult(
            mode: mode.rawValue,
            reservePercent: ProvenancedDTO(from: reserve),
            optimisticMiles: ProvenancedDTO(from: makeBand(realistic * 1.15)),
            realisticMiles: ProvenancedDTO(from: makeBand(realistic)),
            conservativeMiles: ProvenancedDTO(from: makeBand(realistic * 0.80))
        )
    }

    func searchDestinations(_ args: SearchDestinationsArgs) async throws -> SearchDestinationsResult {
        let center = currentOrigin()
        let category = DetourCategory.allCases.first { $0.rawValue.caseInsensitiveCompare(args.category ?? "") == .orderedSame } ?? .food
        let places = try await placesClient.search(query: DetourQuery(category: category, textQuery: args.query), near: center)
        let visited = Set(((try? modelContext?.fetch(FetchDescriptor<TripRecord>())) ?? []).flatMap(\.visitedPlaceIDs))
        let excludeVisited = args.exclude_visited ?? true
        var excludedCount = 0
        let repo = modelContext.map { ParkingRepository(container: $0.container) }
        let rangeMiles = getPersonalizedRange(PersonalizedRangeArgs(mode: nil, reserve_pct: nil)).realisticMiles.value ?? 12.0

        var candidates: [DestinationCandidateDTO] = []
        for place in places {
            if excludeVisited && visited.contains(place.id) { excludedCount += 1; continue }
            let distMiles = center.distance(to: place.coordinate) / EnergyPredictor.metersPerMile
            let rackID = (try? repo?.recommendRacks(near: place.coordinate))?.first?.spot.id
            candidates.append(DestinationCandidateDTO(
                placeID: place.id, name: place.name,
                coordinate: CoordinateDTO(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude),
                categories: place.types, reachable: distMiles * 2 <= rangeMiles, nearestRackID: rackID
            ))
        }
        return SearchDestinationsResult(candidates: Array(candidates.prefix(5)), excludedVisitedCount: excludedCount)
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

    func currentOrigin() -> GeoCoordinate {
        ride.camera.value?.target ?? ride.data.parking?.coordinate ?? GeoCoordinate(latitude: 30.6152, longitude: -96.3429)
    }

    func currentSnapshot(at date: Date = Date()) -> LearningSnapshot {
        intelligence?.snapshot(at: date) ?? LearningSnapshot(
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
