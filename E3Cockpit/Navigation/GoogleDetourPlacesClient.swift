import Foundation

enum DetourCategory: String, CaseIterable, Sendable {
    case coffee = "Coffee"
    case food = "Food"
    case grocery = "Grocery"
    case bikeShop = "Bike Shop"
    case pharmacy = "Pharmacy"

    var includedTypes: [String] {
        switch self {
        case .coffee: ["coffee_shop", "cafe"]
        case .food: ["restaurant", "meal_takeaway"]
        case .grocery: ["grocery_store", "supermarket"]
        case .bikeShop: ["bicycle_store"]
        case .pharmacy: ["pharmacy", "drugstore"]
        }
    }

    func matches(_ types: [String]) -> Bool {
        types.isEmpty || !Set(types).isDisjoint(with: includedTypes)
    }
}

struct DetourQuery: Sendable {
    let category: DetourCategory
    var textQuery: String? = nil
    var radiusMeters: Double = 1_500
    var dwellDuration: TimeInterval = 300
    var maxCandidates: Int = 8
    var insertionIndex: Int? = nil
}

struct DetourPlace: Sendable, Equatable {
    let id: String
    let name: String
    let coordinate: GeoCoordinate
    let types: [String]
}

protocol DetourPlacesProviding: Sendable {
    func search(query: DetourQuery, near center: GeoCoordinate) async throws -> [DetourPlace]
}

struct GoogleDetourPlacesClient: DetourPlacesProviding {
    static let fieldMask = "places.id,places.displayName,places.location,places.types"

    private let key: String
    private let transport: NavigationTransport
    private let quotaGate: NavigationQuotaGate?

    init(
        key: String? = Bundle.main.object(forInfoDictionaryKey: "GoogleMapsAPIKey") as? String,
        quotaGate: NavigationQuotaGate? = nil,
        transport: NavigationTransport? = nil
    ) {
        self.key = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.quotaGate = quotaGate
        self.transport = transport ?? { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            let headers = (response as? HTTPURLResponse)?.allHeaderFields.reduce(into: [String: String]()) {
                if let k = $1.key as? String, let v = $1.value as? String { $0[k] = v }
            } ?? [:]
            return NavigationHTTPResponse(
                data: data,
                statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0,
                headers: headers
            )
        }
    }

    func search(query: DetourQuery, near center: GeoCoordinate) async throws -> [DetourPlace] {
        try Task.checkCancellation()
        guard !key.isEmpty, !key.hasPrefix("$(") else { throw NavigationFailure.missingKey }
        guard center.isValid else { throw NavigationFailure.invalidInput }

        let radius = min(5_000, max(100, query.radiusMeters))
        let circle: [String: Any] = [
            "center": ["latitude": center.latitude, "longitude": center.longitude],
            "radius": radius
        ]
        let trimmed = query.textQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isText = !trimmed.isEmpty
        let endpoint = isText
            ? "https://places.googleapis.com/v1/places:searchText"
            : "https://places.googleapis.com/v1/places:searchNearby"
        guard let url = URL(string: endpoint) else { throw NavigationFailure.invalidInput }

        let resultCount = min(20, max(1, query.maxCandidates * 2))
        var body: [String: Any] = [:]
        if isText {
            body["textQuery"] = trimmed
            body["pageSize"] = resultCount
            body["locationBias"] = ["circle": circle]
            body["includedType"] = query.category.includedTypes.first ?? "restaurant"
        } else {
            body["maxResultCount"] = resultCount
            body["includedTypes"] = query.category.includedTypes
            body["locationRestriction"] = ["circle": circle]
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "X-Goog-Api-Key")
        request.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        request.setValue(Self.fieldMask, forHTTPHeaderField: "X-Goog-FieldMask")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let response: NavigationHTTPResponse
        if let quotaGate {
            let norm = "\(query.category.rawValue)|\(trimmed)|\(POSIXFormatting.decimal(center.latitude, places: 4)),\(POSIXFormatting.decimal(center.longitude, places: 4))|\(Int(radius))"
            response = try await quotaGate.execute(
                service: .googlePlaces, operation: isText ? "searchText" : "searchNearby",
                normalizedInput: norm, credentialScope: key, units: 1
            ) { [request] in request }
        } else {
            response = try await transport(request)
        }
        switch response.statusCode {
        case 200...299: break
        case 401, 403: throw NavigationFailure.denied
        case 429: throw NavigationFailure.quota
        default: throw NavigationFailure.offline
        }
        let decoded = try JSONDecoder().decode(PlacesResponse.self, from: response.data)
        return (decoded.places ?? []).compactMap { place in
            guard place.location.isValid, !place.id.isEmpty else { return nil }
            return DetourPlace(id: place.id, name: place.displayName.text,
                               coordinate: place.location, types: place.types ?? [])
        }
    }

    private struct PlacesResponse: Decodable {
        struct Place: Decodable {
            struct Name: Decodable { let text: String }
            let id: String
            let displayName: Name
            let location: GeoCoordinate
            let types: [String]?
        }
        let places: [Place]?
    }
}
