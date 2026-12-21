import Foundation
import Observation

struct CampusGeofenceZone: Identifiable, Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case dismount = "Dismount"
        case construction = "Construction"
    }

    var id: UUID = UUID()
    var name: String
    var kind: Kind
    var latitude: Double
    var longitude: Double
    var radiusMeters: Double
    var avoidInRouting: Bool = true
    var createdAt: Date = .now

    var coordinate: GeoCoordinate { GeoCoordinate(latitude: latitude, longitude: longitude) }
}

struct GeofenceApproachAlert: Equatable, Sendable {
    let zone: CampusGeofenceZone
    let distanceMeters: Double
    let isInside: Bool

    var headline: String {
        if isInside {
            return "\(zone.kind.rawValue) zone: \(zone.name)"
        }
        return "\(zone.kind.rawValue) ahead (\(Int(distanceMeters.rounded()))m): \(zone.name)"
    }
}

/// Manages user-dropped campus dismount and construction geofences.
/// Feeds into route scoring/penalties and Cockpit approach heads-up alerts.
@MainActor
@Observable
final class CampusGeofenceStore {
    static let shared = CampusGeofenceStore()
    static let storageKey = "campus.geofences.v1"

    private let defaults: UserDefaults
    private(set) var zones: [CampusGeofenceZone] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.zones = Self.load(defaults: defaults)
    }

    func addZone(
        name: String,
        kind: CampusGeofenceZone.Kind,
        at coordinate: GeoCoordinate,
        radiusMeters: Double = 45,
        avoidInRouting: Bool = true
    ) {
        guard coordinate.isValid else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let zone = CampusGeofenceZone(
            name: trimmed.isEmpty ? "\(kind.rawValue) Zone" : trimmed,
            kind: kind,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude,
            radiusMeters: max(15, min(250, radiusMeters)),
            avoidInRouting: avoidInRouting
        )
        zones.append(zone)
        persist()
    }

    func removeZone(id: UUID) {
        zones.removeAll { $0.id == id }
        persist()
    }

    func toggleAvoid(id: UUID) {
        guard let idx = zones.firstIndex(where: { $0.id == id }) else { return }
        zones[idx].avoidInRouting.toggle()
        persist()
    }

    /// Returns an approach or inside-zone alert if the rider is within `leadMeters` of any zone.
    func nearestApproach(to coordinate: GeoCoordinate, leadMeters: Double = 60) -> GeofenceApproachAlert? {
        guard coordinate.isValid else { return nil }
        var best: GeofenceApproachAlert?
        for zone in zones {
            let centerDist = GeoMath.distanceMeters(coordinate, zone.coordinate)
            let edgeDist = max(0, centerDist - zone.radiusMeters)
            let inside = centerDist <= zone.radiusMeters
            guard inside || edgeDist <= leadMeters else { continue }
            let alert = GeofenceApproachAlert(zone: zone, distanceMeters: edgeDist, isInside: inside)
            if let existing = best {
                if alert.isInside && !existing.isInside || alert.distanceMeters < existing.distanceMeters {
                    best = alert
                }
            } else {
                best = alert
            }
        }
        return best
    }

    /// Additional time penalty (seconds) for a polyline passing through active geofences.
    nonisolated static func routePenaltySeconds(
        for polyline: [GeoCoordinate],
        zones: [CampusGeofenceZone]
    ) -> Double {
        guard !polyline.isEmpty, !zones.isEmpty else { return 0 }
        var penalty = 0.0
        for zone in zones where zone.avoidInRouting {
            let hits = polyline.contains { point in
                GeoMath.distanceMeters(point, zone.coordinate) <= zone.radiusMeters
            }
            if hits {
                // Construction zones incur a heavy avoidance penalty; dismount zones model walk-speed slowdown.
                penalty += (zone.kind == .construction) ? 240.0 : 90.0
            }
        }
        return penalty
    }

    nonisolated static func load(defaults: UserDefaults = .standard) -> [CampusGeofenceZone] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([CampusGeofenceZone].self, from: data) else {
            return []
        }
        return decoded
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(zones) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}
