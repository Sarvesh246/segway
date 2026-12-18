import Foundation
import SwiftData

protocol PlacesDiscoveryTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

struct URLSessionPlacesTransport: PlacesDiscoveryTransport {
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await URLSession.shared.data(for: request)
    }
}

struct DiscoveredDestination: Equatable, Identifiable, Sendable {
    var id: String { placeID }
    let placeID: String
    let name: String
    let coordinate: GeoCoordinate
    let address: String?
    let types: [String]
    let nearestRackID: String?
    let roundTripWh: P3<Double>
    let isOpenNow: Bool?
    let weekdayHours: [String]
    let rating: Double?
    let priceLevel: Int?
    let fromCache: Bool
}

@MainActor
final class DestinationDiscoveryService {
    static let proFieldMask = "places.id,places.displayName,places.location,places.types,places.formattedAddress"
    static let enterpriseFieldMask = "id,regularOpeningHours,rating,userRatingCount,priceLevel"
    static let maxEnterpriseSurvivors = 5
    static let monthlyEnterpriseCap = 1_000

    private let credentials: KeychainCredentialStore
    private let transport: any PlacesDiscoveryTransport
    private let modelContext: ModelContext?
    private let energyPredictor = EnergyPredictor()

    private(set) var cachedEnterprise: [String: EnterprisePlacePayload] = [:]
    private(set) var monthlyEnterpriseFetches = 0 {
        didSet {
            guard persistsUsage else { return }
            UserDefaults.standard.set(monthlyEnterpriseFetches, forKey: Self.usageKey())
        }
    }
    private var persistsUsage = false

    private static func usageKey(_ date: Date = .now) -> String {
        let parts = QuotaPersistedState.billingCalendar.dateComponents([.year, .month], from: date)
        return "copilot.enterpriseFetches.\(parts.year ?? 0)-\(parts.month ?? 0)"
    }

    init(
        credentials: KeychainCredentialStore = .shared,
        transport: any PlacesDiscoveryTransport = URLSessionPlacesTransport(),
        modelContext: ModelContext? = nil
    ) {
        self.credentials = credentials
        self.transport = transport
        self.modelContext = modelContext
        // The monthly cap must survive relaunches.
        self.monthlyEnterpriseFetches = UserDefaults.standard.integer(forKey: Self.usageKey())
        self.persistsUsage = true
    }

    func discover(
        query: String,
        origin: GeoCoordinate,
        chargePercent: P3<Double>,
        reservePercent: Double = 10.0,
        baselines: EnergyBaselines = EnergyBaselines(),
        usableCapacityWh: Double = EnergyPredictor.priorCapacityWh,
        excludeVisited: Bool = true
    ) async throws -> [DiscoveredDestination] {
        guard origin.isValid, let apiKey = try credentials.string(for: .googleMapsAPIKey), !apiKey.isEmpty else {
            return []
        }

        // Stage 1: Pro/Essentials Text Search ONLY
        let rawPlaces = try await searchTextPro(query: query, near: origin, apiKey: apiKey)

        // Stage 2: Exclude visited TripRecord venues + local parking & EnergyPredictor feasibility filter
        let visitedIDs = Set(((try? modelContext?.fetch(FetchDescriptor<TripRecord>())) ?? []).flatMap(\.visitedPlaceIDs))
        let repo = modelContext.map { ParkingRepository(container: $0.container) }
        let availableWh = chargePercent.value.map { max(0, ($0 - reservePercent) / 100.0 * usableCapacityWh) } ?? 0

        var survivors: [(place: ProPlaceItem, rackID: String?, roundTripWh: P3<Double>, distanceMeters: Double)] = []
        for place in rawPlaces {
            if excludeVisited && visitedIDs.contains(place.id) { continue }
            let coord = GeoCoordinate(latitude: place.location.latitude, longitude: place.location.longitude)
            guard coord.isValid else { continue }
            let rackID = (try? repo?.recommendRacks(near: coord))?.first?.spot.id
            if modelContext != nil && rackID == nil { continue }

            let distMeters = max(100, origin.distance(to: coord) * 1.25)
            let miles = distMeters / EnergyPredictor.metersPerMile
            let whPerMile = baselines[.drive].value ?? 15.0
            let rtWh = miles * 2.0 * whPerMile
            if chargePercent.value != nil && rtWh > availableWh { continue }

            survivors.append((place, rackID, .estimated(rtWh, confidence: 0.7, sampleCount: 1), distMeters))
        }

        let topSurvivors = Array(survivors.sorted { $0.distanceMeters < $1.distanceMeters }.prefix(Self.maxEnterpriseSurvivors))

        // Stage 3: Enterprise Place Details ONLY for top 3-5 surviving candidates, cached indefinitely
        var results: [DiscoveredDestination] = []
        for item in topSurvivors {
            let (details, wasCached) = await fetchEnterpriseIfAllowed(placeID: item.place.id, apiKey: apiKey)
            results.append(DiscoveredDestination(
                placeID: item.place.id,
                name: item.place.displayName.text,
                coordinate: GeoCoordinate(latitude: item.place.location.latitude, longitude: item.place.location.longitude),
                address: item.place.formattedAddress,
                types: item.place.types ?? [],
                nearestRackID: item.rackID,
                roundTripWh: item.roundTripWh,
                isOpenNow: details?.regularOpeningHours?.openNow,
                weekdayHours: details?.regularOpeningHours?.weekdayDescriptions ?? [],
                rating: details?.rating,
                priceLevel: details?.priceLevelInt,
                fromCache: wasCached
            ))
        }
        return results
    }

    private func searchTextPro(query: String, near origin: GeoCoordinate, apiKey: String) async throws -> [ProPlaceItem] {
        var req = URLRequest(url: URL(string: "https://places.googleapis.com/v1/places:searchText")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "X-Goog-Api-Key")
        req.setValue(Self.proFieldMask, forHTTPHeaderField: "X-Goog-FieldMask")
        req.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        let body: [String: Any] = [
            "textQuery": query,
            "maxResultCount": 12,
            "locationBias": ["circle": ["center": ["latitude": origin.latitude, "longitude": origin.longitude], "radius": 5_000.0]]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, res) = try await transport.data(for: req)
        guard let http = res as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return [] }
        return (try? JSONDecoder().decode(ProSearchResponse.self, from: data).places) ?? []
    }

    private func fetchEnterpriseIfAllowed(placeID: String, apiKey: String) async -> (EnterprisePlacePayload?, Bool) {
        if let cached = cachedEnterprise[placeID] { return (cached, true) }
        guard monthlyEnterpriseFetches < Self.monthlyEnterpriseCap,
              let url = URL(string: "https://places.googleapis.com/v1/places/\(placeID)") else {
            return (nil, false)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(apiKey, forHTTPHeaderField: "X-Goog-Api-Key")
        req.setValue(Self.enterpriseFieldMask, forHTTPHeaderField: "X-Goog-FieldMask")
        req.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        guard let (data, res) = try? await transport.data(for: req),
              let http = res as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(EnterprisePlacePayload.self, from: data) else {
            return (nil, false)
        }
        monthlyEnterpriseFetches += 1
        cachedEnterprise[placeID] = decoded
        return (decoded, false)
    }
}

private struct ProSearchResponse: Decodable { let places: [ProPlaceItem]? }
private struct ProPlaceItem: Decodable {
    struct DisplayName: Decodable { let text: String }
    struct LatLng: Decodable { let latitude: Double; let longitude: Double }
    let id: String; let displayName: DisplayName; let location: LatLng
    let types: [String]?; let formattedAddress: String?
}

struct EnterprisePlacePayload: Codable, Equatable, Sendable {
    struct OpeningHours: Codable, Equatable, Sendable {
        let openNow: Bool?
        let weekdayDescriptions: [String]?
    }
    let id: String
    let regularOpeningHours: OpeningHours?
    let rating: Double?
    let userRatingCount: Int?
    let priceLevel: String?

    var priceLevelInt: Int? {
        switch priceLevel {
        case "PRICE_LEVEL_FREE": 0
        case "PRICE_LEVEL_INEXPENSIVE": 1
        case "PRICE_LEVEL_MODERATE": 2
        case "PRICE_LEVEL_EXPENSIVE": 3
        case "PRICE_LEVEL_VERY_EXPENSIVE": 4
        default: nil
        }
    }
}
