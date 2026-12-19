import Foundation

/// Where the rider is, in the terms that change what they're likely to ask.
enum CopilotPlaceKind: String, Codable, Sendable {
    case home, campus, elsewhere, unknown
}

/// One thing the rider asked, and the situation they asked it in. Never leaves the phone.
struct CopilotAsk: Codable, Equatable, Sendable {
    var topic: String
    var text: String
    var date: Date
    var place: CopilotPlaceKind
    var previous: String?
    /// Opened the chat with it, so it makes sense on its own.
    var opener: Bool
}

struct CopilotSighting: Codable, Equatable, Sendable {
    var coordinate: GeoCoordinate
    var date: Date
}

/// What the app has learned about this rider's habits and places.
struct CopilotHabitStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let calendar: Calendar
    private static let asksKey = "copilot.asks"
    private static let sightingsKey = "copilot.sightings"
    private static let savedKey = "copilot.places"
    static let campusCentre = GeoCoordinate(latitude: 30.6152, longitude: -96.3429)

    init(defaults: UserDefaults = .standard, calendar: Calendar = .current) {
        self.defaults = defaults
        self.calendar = calendar
    }

    var asks: [CopilotAsk] { load(Self.asksKey) ?? [] }
    private var sightings: [CopilotSighting] { load(Self.sightingsKey) ?? [] }
    private var saved: [String: GeoCoordinate] { load(Self.savedKey) ?? [:] }

    func record(_ ask: CopilotAsk) {
        var entry = ask
        entry.text = String(ask.text.prefix(80))
        save(Array((asks + [entry]).suffix(300)), Self.asksKey)
    }

    /// At most one sighting an hour, so an idle afternoon doesn't outvote a week of nights.
    func observe(_ coordinate: GeoCoordinate, at date: Date = .now) {
        guard coordinate.isValid else { return }
        var all = sightings
        if let last = all.last, date.timeIntervalSince(last.date) < 3_600,
           last.coordinate.distance(to: coordinate) < 250 { return }
        all.append(.init(coordinate: coordinate, date: date))
        save(Array(all.suffix(400)), Self.sightingsKey)
    }

    func setPlace(_ kind: CopilotPlaceKind, at coordinate: GeoCoordinate) {
        var all = saved
        all[kind.rawValue] = coordinate
        save(all, Self.savedKey)
    }

    /// The rider's own word wins; otherwise it is learned from where they are at night or in class hours.
    func coordinate(of kind: CopilotPlaceKind) -> GeoCoordinate? {
        if let set = saved[kind.rawValue] { return set }
        switch kind {
        case .home:
            return usualSpot { hour, _ in hour >= 22 || hour < 7 }
        case .campus:
            let daytime = usualSpot { hour, weekday in (9..<17).contains(hour) && (2...6).contains(weekday) }
            guard let daytime else { return nil }
            // Days spent at home must not be mistaken for class.
            if let home = coordinate(of: .home), home.distance(to: daytime) <= 300 { return nil }
            return daytime
        case .elsewhere, .unknown:
            return nil
        }
    }

    func kind(of coordinate: GeoCoordinate?) -> CopilotPlaceKind {
        guard let coordinate, coordinate.isValid else { return .unknown }
        if let home = self.coordinate(of: .home), home.distance(to: coordinate) < 200 { return .home }
        if let campus = self.coordinate(of: .campus), campus.distance(to: coordinate) < 700 { return .campus }
        return Self.campusCentre.distance(to: coordinate) < 1_300 ? .campus : .elsewhere
    }

    /// The spot seen on the most separate days at the matching times; three days before it counts.
    private func usualSpot(_ matches: (_ hour: Int, _ weekday: Int) -> Bool) -> GeoCoordinate? {
        var spots: [(centre: GeoCoordinate, days: Set<Date>)] = []
        for sighting in sightings {
            let parts = calendar.dateComponents([.hour, .weekday], from: sighting.date)
            guard matches(parts.hour ?? 0, parts.weekday ?? 1) else { continue }
            let day = calendar.startOfDay(for: sighting.date)
            if let index = spots.firstIndex(where: { $0.centre.distance(to: sighting.coordinate) < 200 }) {
                spots[index].days.insert(day)
            } else {
                spots.append((sighting.coordinate, [day]))
            }
        }
        return spots.filter { $0.days.count >= 3 }.max { $0.days.count < $1.days.count }?.centre
    }

    private func load<T: Decodable>(_ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }
}
