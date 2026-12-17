import Foundation
import SwiftData

extension CopilotProvider {
    struct Destination {
        let stop: StopNode
        let rack: ParkingSpot
        var end: Date?
    }

    typealias Selection = (title: String, summary: String, items: [Destination])

    func destinations(_ intent: Intent, origin: GeoCoordinate) async throws -> Selection {
        switch intent {
        case .food:
            let history = try context.fetch(FetchDescriptor<TripRecord>())
            let exclude = declined.union(history.flatMap(\.visitedPlaceIDs))
            let options = try await sources.search("restaurants", near: origin, food: true)
            for var stop in options {
                guard !exclude.contains(stop.placeID ?? ""), !exclude.contains(TripSources.key(stop.coordinate)),
                      let rack = try recommendedRack(stop) else { continue }
                stop.dwellDuration = 1_800
                stop.preferredRackID = rack.id
                return ("Food · \(stop.title)", "No visit in your saved rides. Assumes 30 minutes for food.",
                        [.init(stop: stop, rack: rack)])
            }
            throw TripSources.Missing("No new restaurant with a nearby eligible rack was found.")
        case .classes:
            let events = try await sources.classes(now: .now)
            guard !events.isEmpty else { throw TripSources.Missing("No upcoming timed Calendar events today.") }
            var items: [Destination] = []
            for event in events {
                guard let start = event.start.value, let end = event.end.value, end >= start else {
                    throw TripSources.Missing("Missing class times for \(event.title).")
                }
                var item = try await destination(event, origin: origin, deadline: start, dwell: end.timeIntervalSince(start))
                item.end = end
                items.append(item)
            }
            return ("Today’s schedule", "Checking all upcoming timed Calendar events today as possible classes.", items)
        case .errands:
            let tasks = try await sources.errands(now: .now)
            guard !tasks.isEmpty else { throw TripSources.Missing("No incomplete reminders due this week.") }
            var items: [Destination] = []
            for task in tasks {
                guard let due = task.dueAt.value else { throw TripSources.Missing("Missing due time for \(task.title).") }
                let event = DatebookEvent(id: task.id, title: task.title, start: task.dueAt, end: task.dueAt,
                                          room: task.locationText, locationText: task.locationText)
                let item = try await destination(event, origin: origin, deadline: due.addingTimeInterval(-600), dwell: 600)
                items.append(item)
            }
            let stops = TripEngine.ordered(items.map(\.stop), from: origin)
            let ordered = stops.compactMap { stop in items.first { $0.stop.id == stop.id } }
            return ("Weekly errands", "One loop for this week’s incomplete reminders, nearest first within each due day. Assumes 10 minutes per stop.", ordered)
        case .parking: throw TripSources.Missing("Use the saved parking lookup.")
        case .range: throw TripSources.Missing("Use the local range estimate.")
        }
    }

    private func destination(_ event: DatebookEvent, origin: GeoCoordinate,
                             deadline: Date, dwell: TimeInterval) async throws -> Destination {
        let bindings = try context.fetch(FetchDescriptor<VenueBinding>())
        let binding = bindings.first { $0.matches(event) }
        let coordinate: GeoCoordinate
        var name = event.title
        if let binding, binding.coordinate.isValid {
            coordinate = binding.coordinate
        } else {
            guard let label = event.locationText?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !label.isEmpty, !label.contains("://") else {
                throw TripSources.Missing("Add a physical location for “\(event.title)” before checking the whole trip.")
            }
            let matches = try await sources.search(label, near: origin, food: false)
            guard let match = matches.first else {
                throw TripSources.Missing("Maps couldn’t locate “\(label)”.")
            }
            coordinate = match.coordinate
            name += " · " + match.title
        }
        var stop = StopNode(title: name, coordinate: coordinate, timing: .fixedDeadline(deadline),
                            dwellDuration: dwell, preferredRackID: binding?.preferredRackID)
        guard let rack = try recommendedRack(stop) else {
            throw TripSources.Missing("No eligible rack near \(name). Add a nearby rack to plan this trip.")
        }
        stop.preferredRackID = rack.id
        return Destination(stop: stop, rack: rack)
    }

    private func recommendedRack(_ stop: StopNode) throws -> ParkingSpot? {
        let options = try parking.recommendRacks(near: stop.coordinate, buildingKey: stop.title)
            .map(\.spot).filter { $0.zoneRule != .noRide && $0.parkingRestriction != .conditional }
        return options.first(where: { $0.id == stop.preferredRackID }) ?? options.first
    }
}
