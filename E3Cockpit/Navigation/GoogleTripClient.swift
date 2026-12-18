import Foundation

/// Send only the location query and coordinates. Calendar titles and telemetry stay on device.
struct GoogleTripClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)
    private let key: String
    private let transport: Transport
    var configured: Bool { !key.isEmpty && !key.hasPrefix("$(") }

    init(key: String? = MapsConfiguration.key, transport: Transport? = nil) {
        let resolved = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.key = resolved
        self.transport = transport ?? Self.gated(by: .shared, key: resolved)
    }

    /// Production requests pass through the shared quota gate.
    private static func gated(by gate: NavigationQuotaGate, key: String) -> Transport {
        { request in
            let service: QuotaService = request.url?.host?.hasPrefix("places") == true ? .googlePlaces : .googleRoutes
            let response = try await gate.execute(
                service: service,
                operation: request.url?.path ?? "",
                normalizedInput: String(decoding: request.httpBody ?? Data(), as: UTF8.self),
                credentialScope: key
            ) { request }
            return (response.data, response.statusCode)
        }
    }

    private func request(_ url: String, fields: String, body: [String: Any]) throws -> URLRequest {
        guard configured, let endpoint = URL(string: url) else {
            throw TripSources.Missing("Set GOOGLE_MAPS_API_KEY to use Google Places and Routes.")
        }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "X-Goog-Api-Key")
        request.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        request.setValue(fields, forHTTPHeaderField: "X-Goog-FieldMask")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func fetch<T: Decodable>(_ request: URLRequest, service: String) async throws -> T {
        try Task.checkCancellation()
        let (data, status) = try await transport(request)
        switch status {
        case 200...299: return try JSONDecoder().decode(T.self, from: data)
        case 401, 403: throw TripSources.Missing("Check Google \(service) access for this app’s API key.")
        case 429: throw TripSources.Missing("Google \(service) limit reached. Try again later.")
        default: throw TripSources.Missing("Google \(service) couldn’t complete this request (\(status)).")
        }
    }

    private struct Search: Decodable {
        struct Place: Decodable {
            struct Name: Decodable { let text: String }
            let id: String
            let displayName: Name
            let formattedAddress: String?
            let location: GeoCoordinate
        }
        let places: [Place]?
    }

    func search(_ text: String, near origin: GeoCoordinate?, food: Bool) async throws -> [StopNode] {
        var body: [String: Any] = [
            "textQuery": text, "pageSize": food ? 12 : 10
        ]
        if let origin, origin.isValid {
            let center = ["latitude": origin.latitude, "longitude": origin.longitude]
            body["locationBias"] = ["circle": ["center": center, "radius": 5_000] as [String: Any]]
        }
        if food {
            body["includedType"] = "restaurant"
            body["strictTypeFiltering"] = true
        }
        let request = try request("https://places.googleapis.com/v1/places:searchText",
                                  fields: "places.id,places.displayName,places.formattedAddress,places.location", body: body)
        let response: Search = try await fetch(request, service: "Places")
        return (response.places ?? []).compactMap { place in
            guard place.location.isValid, !place.id.isEmpty,
                  !food || (origin.map { $0.distance(to: place.location) <= 5_000 } ?? true) else { return nil }
            return StopNode(title: place.displayName.text, subtitle: place.formattedAddress, coordinate: place.location, placeID: place.id)
        }
    }

    private struct Directions: Decodable {
        struct Route: Decodable {
            struct Polyline: Decodable {
                struct Line: Decodable { let coordinates: [[Double]] }
                let geoJsonLinestring: Line
            }
            struct Leg: Decodable {
                struct Step: Decodable {
                    struct Cue: Decodable { let instructions: String? }
                    struct Endpoint: Decodable { let latLng: GeoCoordinate }
                    let navigationInstruction: Cue?
                    let endLocation: Endpoint?
                }
                let steps: [Step]?
            }
            let duration: String
            let distanceMeters: Double
            let polyline: Polyline
            let legs: [Leg]
        }
        let routes: [Route]?
    }

    func path(from a: GeoCoordinate, to b: GeoCoordinate, walking: Bool) async throws -> TripEngine.Path {
        func waypoint(_ p: GeoCoordinate) -> [String: Any] {
            ["location": ["latLng": ["latitude": p.latitude, "longitude": p.longitude]]]
        }
        let mask = "routes.distanceMeters,routes.duration,routes.polyline.geoJsonLinestring," +
            "routes.legs.steps.navigationInstruction.instructions,routes.legs.steps.endLocation.latLng"
        let request = try request("https://routes.googleapis.com/directions/v2:computeRoutes", fields: mask,
            body: ["origin": waypoint(a), "destination": waypoint(b), "travelMode": walking ? "WALK" : "BICYCLE",
                   "polylineEncoding": "GEO_JSON_LINESTRING"])
        let response: Directions = try await fetch(request, service: "Routes")
        guard let route = response.routes?.first, route.duration.last == "s",
              let seconds = Double(route.duration.dropLast()), seconds.isFinite, seconds > 0,
              route.distanceMeters > 0 else {
            throw TripSources.Missing("No \(walking ? "walking" : "cycling") route found for this leg.")
        }
        let points = try route.polyline.geoJsonLinestring.coordinates.map { pair -> GeoCoordinate in
            guard pair.count >= 2 else { throw TripSources.Missing("Incomplete route geometry.") }
            let point = GeoCoordinate(latitude: pair[1], longitude: pair[0])
            guard point.isValid else { throw TripSources.Missing("Invalid route geometry.") }
            return point
        }
        guard points.count >= 2 else { throw TripSources.Missing("Missing route geometry.") }
        let steps = route.legs.flatMap { $0.steps ?? [] }.compactMap { step -> TripEngine.Path.Step? in
            guard let text = step.navigationInstruction?.instructions, !text.isEmpty,
                  let end = step.endLocation?.latLng, end.isValid else { return nil }
            return .init(instruction: text, end: end)
        }
        return .init(points: points, steps: steps, seconds: seconds, miles: route.distanceMeters / 1_609.344)
    }
}
