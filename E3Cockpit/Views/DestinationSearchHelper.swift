import Foundation
import MapKit
import SwiftUI

struct DestinationMatch: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String?
    let coordinate: GeoCoordinate
}

struct PinnedDestination: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var title: String
    var subtitle: String?
    var coordinate: GeoCoordinate
}

enum QuickDestinationStore {
    private static let key = "maps.quickDestinations"

    static let defaults: [PinnedDestination] = [
        PinnedDestination(
            title: "MSC Student Center",
            subtitle: "Texas A&M Campus",
            coordinate: GeoCoordinate(latitude: 30.6122, longitude: -96.3413)
        ),
        PinnedDestination(
            title: "Zachry Engineering",
            subtitle: "Engineering Education Complex",
            coordinate: GeoCoordinate(latitude: 30.6213, longitude: -96.3404)
        ),
        PinnedDestination(
            title: "Evans Library",
            subtitle: "Sterling C. Evans Library",
            coordinate: GeoCoordinate(latitude: 30.6170, longitude: -96.3389)
        )
    ]

    static func load(defaults store: UserDefaults = .standard) -> [PinnedDestination] {
        guard let data = store.data(forKey: key),
              let decoded = try? JSONDecoder().decode([PinnedDestination].self, from: data) else {
            return defaults
        }
        return decoded
    }

    static func save(_ items: [PinnedDestination], defaults store: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(items) {
            store.set(data, forKey: key)
        }
    }

    static func isPinned(_ match: DestinationMatch, in items: [PinnedDestination]) -> Bool {
        items.contains { $0.title == match.title && $0.coordinate.distance(to: match.coordinate) < 25 }
    }

    @discardableResult
    static func toggle(_ match: DestinationMatch, defaults store: UserDefaults = .standard) -> [PinnedDestination] {
        var items = load(defaults: store)
        if let idx = items.firstIndex(where: { $0.title == match.title && $0.coordinate.distance(to: match.coordinate) < 25 }) {
            items.remove(at: idx)
        } else {
            items.insert(
                PinnedDestination(title: match.title, subtitle: match.subtitle, coordinate: match.coordinate),
                at: 0
            )
            if items.count > 6 { items = Array(items.prefix(6)) }
        }
        save(items, defaults: store)
        return items
    }

    @discardableResult
    static func remove(id: UUID, defaults store: UserDefaults = .standard) -> [PinnedDestination] {
        var items = load(defaults: store)
        items.removeAll { $0.id == id }
        save(items, defaults: store)
        return items
    }
}

enum DestinationSearchProvider {
    @MainActor
    static func search(query: String, near origin: GeoCoordinate?) async throws -> [DestinationMatch] {
        if MapsState.shared.usesGoogle, let key = MapsConfiguration.key {
            do {
                let stops = try await GoogleTripClient(key: key).search(query, near: origin, food: false)
                return stops.map {
                    DestinationMatch(title: $0.title, subtitle: $0.subtitle, coordinate: $0.coordinate)
                }
            } catch {
                // A quota or key problem shouldn't break search while Apple Maps works.
                try Task.checkCancellation()
            }
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        if let origin, origin.isValid {
            request.region = .init(center: origin.mapPoint, latitudinalMeters: 25_000, longitudinalMeters: 25_000)
        }
        let response = try await MKLocalSearch(request: request).start()
        return response.mapItems.map { item in
            let coord = item.location.coordinate
            return DestinationMatch(
                title: item.name ?? query,
                subtitle: item.address?.fullAddress,
                coordinate: GeoCoordinate(latitude: coord.latitude, longitude: coord.longitude)
            )
        }
    }

    @MainActor
    static func route(from a: GeoCoordinate, to b: GeoCoordinate) async throws -> TripEngine.Path? {
        if MapsState.shared.usesGoogle, let key = MapsConfiguration.key {
            do {
                return try await GoogleTripClient(key: key).path(from: a, to: b, walking: false)
            } catch {
                try Task.checkCancellation()
            }
        }
        return try await applePath(from: a, to: b, walking: false)
    }

    /// One cycling leg per stop; nil if any leg has no cycling route.
    @MainActor
    static func stages(for stops: [StopNode], from origin: GeoCoordinate) async throws -> [TripEngine.Stage]? {
        var point = origin
        var legs: [TripEngine.Stage] = []
        for stop in stops {
            try Task.checkCancellation()
            let path = try await route(from: point, to: stop.coordinate)
            try Task.checkCancellation()
            guard let path else { return nil }
            legs.append(.init(stop: stop, rackID: nil, rackName: stop.title, rack: stop.coordinate,
                              ride: path, walk: nil, back: nil))
            point = stop.coordinate
        }
        return legs
    }

    /// Cycling legs never substitute walking directions.
    @MainActor
    static func applePath(from a: GeoCoordinate, to b: GeoCoordinate, walking: Bool) async throws -> TripEngine.Path? {
        let req = MKDirections.Request()
        req.source = MKMapItem(location: .init(latitude: a.latitude, longitude: a.longitude), address: nil)
        req.destination = MKMapItem(location: .init(latitude: b.latitude, longitude: b.longitude), address: nil)
        req.transportType = walking ? .walking : .cycling
        let response = try await MKDirections(request: req).calculate()
        guard let route = response.routes.first, route.distance > 0 else { return nil }
        return path(from: route)
    }

    private static func path(from route: MKRoute) -> TripEngine.Path {
        func coords(_ line: MKPolyline) -> [GeoCoordinate] {
            (0..<line.pointCount).map {
                let c = line.points()[$0].coordinate
                return GeoCoordinate(latitude: c.latitude, longitude: c.longitude)
            }
        }
        let steps: [TripEngine.Path.Step] = route.steps.compactMap { step in
            guard !step.instructions.isEmpty, let end = coords(step.polyline).last else { return nil }
            return .init(instruction: step.instructions, end: end)
        }
        return .init(
            points: coords(route.polyline),
            steps: steps,
            seconds: route.expectedTravelTime,
            miles: route.distance / EnergyPredictor.metersPerMile
        )
    }
}

struct RoutePreviewMap: View {
    let origin: GeoCoordinate
    let stages: [TripEngine.Stage]

    var layers: GoogleMapBridgeView.Layers {
        .init(segments: stages.map {
            .init(points: $0.ride.points, gradePercent: .unavailable(reason: "No elevation profile"))
        }, racks: [.init(title: "Start", coordinate: origin, isRack: false)] + stages.map {
            .init(title: $0.stop.title, coordinate: $0.rack, isRack: $0.rackID != nil)
        })
    }

    var body: some View {
        RideMap(camera: .init(target: origin, tilt: 0), tracking: false, layers: layers, fitPins: true)
    }
}
