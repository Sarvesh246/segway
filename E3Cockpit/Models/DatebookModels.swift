import Foundation
import SwiftData

struct DatebookEvent: Codable, Equatable, Identifiable, Sendable {
    /// The importer supplies a stable, source-qualified ID for this occurrence.
    var id: String
    var title: String
    var start: ProvenancedValue<Date>
    var end: ProvenancedValue<Date>
    var isAllDay: Bool = false
    var timeZoneID: String? = nil
    var room: String? = nil
    var locationText: String? = nil
}

struct DatebookTask: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var dueAt: ProvenancedValue<Date> = .unavailable(reason: "No due date")
    var isCompleted: Bool = false
    var locationText: String? = nil
}

enum VenueMatchField: String, Codable, Sendable {
    case room, title
}

@Model
final class VenueBinding {
    @Attribute(.unique) var id: UUID
    var matchField: VenueMatchField
    var matchText: String
    var coordinate: GeoCoordinate
    var preferredRackID: String?

    init(
        id: UUID = UUID(), matchField: VenueMatchField, matchText: String,
        coordinate: GeoCoordinate, preferredRackID: String? = nil
    ) {
        self.id = id
        self.matchField = matchField
        self.matchText = matchText
        self.coordinate = coordinate
        self.preferredRackID = preferredRackID
    }

    func matches(_ event: DatebookEvent) -> Bool {
        let candidate = matchField == .room ? event.room : event.title
        guard let candidate else { return false }
        let expected = Self.normalized(matchText)
        return !expected.isEmpty && expected == Self.normalized(candidate)
    }

    private static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}
