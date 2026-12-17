import Foundation
import SwiftData

struct LocationMemoryHit: Equatable, Identifiable, Sendable {
    let id: UUID
    let title: String
    let detail: String
    let timestamp: Date
    let spotID: String?
    let coordinate: GeoCoordinate?
}

@MainActor
final class LocationMemoryEngine {
    private let modelContext: ModelContext?

    init(modelContext: ModelContext?) {
        self.modelContext = modelContext
    }

    func search(query: String, now: Date = Date()) -> [LocationMemoryHit] {
        guard let modelContext else { return [] }
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cutoff = parseTimeCutoff(from: normalized, now: now)
        let keywords = extractKeywords(from: normalized)

        // Always query live SwiftData so user deletions are strictly honored.
        let records = ((try? modelContext.fetch(FetchDescriptor<TripRecord>())) ?? [])
            .filter { $0.rideStartedAt >= cutoff }
            .sorted { $0.rideStartedAt > $1.rideStartedAt }

        let spots = ((try? modelContext.fetch(FetchDescriptor<ParkingSpot>())) ?? [])
            .filter { $0.isHidden != true }
        let spotByID = Dictionary(spots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        var hits: [LocationMemoryHit] = []
        for record in records {
            if let spotID = record.parkingSpotID, let spot = spotByID[spotID] {
                let haystack = [spot.name, spot.buildingFavoriteKey, spot.nearbyBuildingKey, spot.walkDestinationKey]
                    .compactMap { $0?.lowercased() }
                    .joined(separator: " ")
                if keywords.isEmpty || keywords.contains(where: { haystack.contains($0) }) {
                    hits.append(LocationMemoryHit(
                        id: record.id,
                        title: spot.name ?? spot.id,
                        detail: "Parked on \(record.rideStartedAt.formatted(date: .abbreviated, time: .shortened))",
                        timestamp: record.rideStartedAt,
                        spotID: spot.id,
                        coordinate: spot.coordinate
                    ))
                }
            }
            for placeID in record.visitedPlaceIDs {
                if keywords.isEmpty || keywords.contains(where: { placeID.lowercased().contains($0) }) {
                    hits.append(LocationMemoryHit(
                        id: UUID(),
                        title: placeID,
                        detail: "Visited on \(record.rideStartedAt.formatted(date: .abbreviated, time: .shortened))",
                        timestamp: record.rideStartedAt,
                        spotID: record.parkingSpotID,
                        coordinate: record.parkingSpotID.flatMap { spotByID[$0]?.coordinate }
                    ))
                }
            }
        }
        return hits
    }

    private func parseTimeCutoff(from query: String, now: Date) -> Date {
        if query.contains("two weeks") || query.contains("2 weeks") {
            return now.addingTimeInterval(-14 * 86_400)
        }
        if query.contains("this week") || query.contains("7d") || query.contains("last week") {
            return now.addingTimeInterval(-7 * 86_400)
        }
        if query.contains("month") || query.contains("30d") {
            return now.addingTimeInterval(-30 * 86_400)
        }
        if query.contains("yesterday") {
            return now.addingTimeInterval(-2 * 86_400)
        }
        return .distantPast
    }

    private func extractKeywords(from query: String) -> [String] {
        let stopWords: Set<String> = [
            "where", "did", "i", "park", "for", "last", "time", "what", "restaurant",
            "visit", "visited", "two", "weeks", "ago", "week", "month", "the", "a", "an",
            "in", "at", "on", "to", "my", "near", "is", "was"
        ]
        return query
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stopWords.contains($0) }
    }
}
