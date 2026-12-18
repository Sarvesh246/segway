import Foundation
import MapKit
import SwiftUI

struct DestinationMatch: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String?
    let coordinate: GeoCoordinate
}

enum DestinationSearchProvider {
    @MainActor
    static func search(query: String, near origin: GeoCoordinate?) async throws -> [DestinationMatch] {
        if MapsState.shared.usesGoogle, let key = MapsConfiguration.key, let origin, origin.isValid {
            let stops = try await GoogleTripClient(key: key).search(query, near: origin, food: false)
            return stops.map {
                DestinationMatch(title: $0.title, subtitle: nil, coordinate: $0.coordinate)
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
            return try await GoogleTripClient(key: key).path(from: a, to: b, walking: false)
        }
        let req = MKDirections.Request()
        req.source = MKMapItem(location: .init(latitude: a.latitude, longitude: a.longitude), address: nil)
        req.destination = MKMapItem(location: .init(latitude: b.latitude, longitude: b.longitude), address: nil)
        req.transportType = .cycling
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
