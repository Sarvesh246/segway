import Foundation

/// Keeps the last auto-park card across relaunches.
enum ParkedCardStore {
    private static let key = "parking.lastCard"

    private struct Stored: Codable {
        var id: String
        var title: String
        var coordinate: GeoCoordinate
        var parkedAt: Date
        var photo: String?
    }

    @MainActor
    static func save(_ card: ParkedCardItem, to defaults: UserDefaults = .standard) {
        guard let parkedAt = card.parkedAt.value else { return }
        let stored = Stored(id: card.id, title: card.title, coordinate: card.coordinate,
                            parkedAt: parkedAt, photo: card.localPhotoFilename)
        defaults.set(try? JSONEncoder().encode(stored), forKey: key)
    }

    static func load(_ defaults: UserDefaults = .standard) -> ParkedCardItem? {
        guard let data = defaults.data(forKey: key),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.coordinate.isValid else { return nil }
        return ParkedCardItem(
            id: stored.id,
            title: stored.title,
            coordinate: stored.coordinate,
            source: .user,
            parkedAt: .stale(stored.parkedAt, lastMeasured: stored.parkedAt),
            isLocked: .unavailable(reason: "Lock state unavailable"),
            walkDuration: .unavailable(reason: "Walk estimate pending"),
            localPhotoFilename: stored.photo,
            zoneRule: .unknown
        )
    }

    static func clear(_ defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
    }
}
