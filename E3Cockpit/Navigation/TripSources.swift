import Foundation
@preconcurrency import EventKit

@MainActor
protocol TripSourcing {
    func checkConfiguration() throws
    func classes(now: Date) async throws -> [DatebookEvent]
    func errands(now: Date) async throws -> [DatebookTask]
    func search(_ text: String, near origin: GeoCoordinate, food: Bool) async throws -> [StopNode]
    func path(from a: GeoCoordinate, to b: GeoCoordinate, walking: Bool) async throws -> TripEngine.Path
}

@MainActor
final class TripSources: TripSourcing {
    struct Missing: LocalizedError {
        let message: String
        var errorDescription: String? { message }
        init(_ message: String) { self.message = message }
    }

    private let store = EKEventStore()
    private let suppliedClient: GoogleTripClient?
    private var client: GoogleTripClient { suppliedClient ?? GoogleTripClient() }

    init(client: GoogleTripClient? = nil) {
        self.suppliedClient = client
    }

    func checkConfiguration() throws {
        guard client.configured else {
            throw Missing("Add a Google key in Settings for Copilot, or use Maps to search directly.")
        }
    }

    func classes(now: Date) async throws -> [DatebookEvent] {
        guard try await store.requestFullAccessToEvents() else {
            throw Missing("Allow Calendar access in Settings to check classes.")
        }
        let end = Calendar.current.dateInterval(of: .day, for: now)?.end ?? now
        let predicate = store.predicateForEvents(withStart: now, end: end, calendars: nil)
        return store.events(matching: predicate).filter {
            !$0.isAllDay && $0.status != .canceled && $0.startDate >= now && $0.startDate < end
        }.sorted { $0.startDate < $1.startDate }.map {
            DatebookEvent(id: $0.calendarItemIdentifier, title: $0.title ?? "Calendar event",
                          start: .measured($0.startDate, at: now), end: .measured($0.endDate, at: now),
                          room: $0.location, locationText: $0.location)
        }
    }

    func errands(now: Date) async throws -> [DatebookTask] {
        guard try await store.requestFullAccessToReminders() else {
            throw Missing("Allow Reminders access in Settings to plan errands.")
        }
        guard let week = Calendar.current.dateInterval(of: .weekOfYear, for: now) else { return [] }
        let predicate = store.predicateForReminders(in: nil)
        return await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { @Sendable reminders in
                let tasks = (reminders ?? []).compactMap { item -> DatebookTask? in
                    guard !item.isCompleted, let parts = item.dueDateComponents,
                          let date = (parts.calendar ?? Calendar.current).date(from: parts),
                          week.start <= date, date < week.end else { return nil }
                    let due = parts.hour == nil ? Calendar.current.dateInterval(of: .day, for: date)?.end ?? date : date
                    return DatebookTask(id: item.calendarItemIdentifier, title: item.title ?? "Errand",
                                        dueAt: .measured(due, at: now), locationText: item.location)
                }
                continuation.resume(returning: tasks)
            }
        }
    }

    static func key(_ point: GeoCoordinate) -> String {
        "geo:\(Int((point.latitude * 100_000).rounded())):\(Int((point.longitude * 100_000).rounded()))"
    }

    func search(_ text: String, near origin: GeoCoordinate, food: Bool = false) async throws -> [StopNode] {
        do {
            return try await client.search(text, near: origin, food: food)
        } catch {
            // Only an API failure falls back; a missing key still explains how to add one.
            try Task.checkCancellation()
            guard client.configured, suppliedClient == nil else { throw error }
            let matches = try await DestinationSearchProvider.search(query: text, near: origin)
            return matches.map { StopNode(title: $0.title, subtitle: $0.subtitle, coordinate: $0.coordinate) }
        }
    }

    func path(from a: GeoCoordinate, to b: GeoCoordinate, walking: Bool) async throws -> TripEngine.Path {
        if a == b { return .init(points: [a], steps: [], seconds: 0, miles: 0) }
        do {
            return try await client.path(from: a, to: b, walking: walking)
        } catch {
            try Task.checkCancellation()
            guard client.configured, suppliedClient == nil,
                  let path = try await DestinationSearchProvider.applePath(from: a, to: b, walking: walking)
            else { throw error }
            return path
        }
    }
}
