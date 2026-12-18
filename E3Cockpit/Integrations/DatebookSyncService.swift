import Foundation
import SwiftData
#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

struct ResolvedDatebookEvent: Equatable, Identifiable, Sendable {
    var id: String { event.id }
    let event: DatebookEvent
    let coordinate: GeoCoordinate?
    let preferredRackID: String?
    let needsVenueBinding: Bool
}

struct VenueBindingPrompt: Equatable, Identifiable, Sendable {
    var id: String { event.id }
    let event: DatebookEvent
    let suggestedMatchField: VenueMatchField
    let suggestedMatchText: String
}

struct DatebookSyncResult: Equatable, Sendable {
    let resolvedEvents: [ResolvedDatebookEvent]
    let tasks: [DatebookTask]
    let pendingVenuePrompts: [VenueBindingPrompt]
    let syncToken: String?
    let syncedAt: Date
}

@MainActor
final class DatebookSyncService {
    static let backgroundTaskIdentifier = "com.e3cockpit.datebook.refresh"

    private let client: DatebookAPIClient
    private let modelContext: ModelContext?

    private(set) var syncToken: String?
    private(set) var eventsByID: [String: DatebookEvent] = [:]
    private(set) var tasksByID: [String: DatebookTask] = [:]
    private(set) var resolvedEvents: [ResolvedDatebookEvent] = []
    private(set) var tasks: [DatebookTask] = []
    private(set) var pendingVenuePrompts: [VenueBindingPrompt] = []
    private(set) var lastSyncedAt: Date?
    private var promptedVenueKeys: Set<String> = []

    init(client: DatebookAPIClient, modelContext: ModelContext? = nil) {
        self.client = client
        self.modelContext = modelContext
    }

    @discardableResult
    func syncForeground(now: Date = Date()) async throws -> DatebookSyncResult {
        let delta = try await client.fetchAll(since: syncToken)
        applyDelta(delta)
        if let next = delta.nextSyncToken {
            syncToken = next
        }
        lastSyncedAt = now
        reconcileBindings()
        return DatebookSyncResult(
            resolvedEvents: resolvedEvents,
            tasks: tasks,
            pendingVenuePrompts: pendingVenuePrompts,
            syncToken: syncToken,
            syncedAt: now
        )
    }

    @discardableResult
    func saveVenueBinding(
        for prompt: VenueBindingPrompt,
        matchField: VenueMatchField? = nil,
        coordinate: GeoCoordinate,
        preferredRackID: String?
    ) throws -> VenueBinding {
        let field = matchField ?? prompt.suggestedMatchField
        let binding = VenueBinding(
            matchField: field,
            matchText: prompt.suggestedMatchText,
            coordinate: coordinate,
            preferredRackID: preferredRackID
        )
        modelContext?.insert(binding)
        try modelContext?.save()
        let key = normalizedVenueKey(prompt.suggestedMatchText)
        pendingVenuePrompts.removeAll { normalizedVenueKey($0.suggestedMatchText) == key }
        reconcileBindings()
        return binding
    }

    func dismissVenuePrompt(_ prompt: VenueBindingPrompt) {
        let key = normalizedVenueKey(prompt.suggestedMatchText)
        promptedVenueKeys.insert(key)
        pendingVenuePrompts.removeAll { normalizedVenueKey($0.suggestedMatchText) == key }
    }

    #if canImport(BackgroundTasks)
    func registerBackgroundTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.backgroundTaskIdentifier, using: nil) { [weak self] task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor [weak self] in
                self?.handleBackgroundRefresh(refreshTask)
            }
        }
    }

    static var isSyncEnabled: Bool {
        UserDefaults.standard.bool(forKey: "datebook.syncEnabled")
    }

    func scheduleBackgroundRefresh(earliestBeginDate: Date = Date().addingTimeInterval(3_600)) {
        guard Self.isSyncEnabled else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.backgroundTaskIdentifier)
        request.earliestBeginDate = earliestBeginDate
        try? BGTaskScheduler.shared.submit(request)
    }

    func handleBackgroundRefresh(_ task: BGAppRefreshTask) {
        guard Self.isSyncEnabled else {
            task.setTaskCompleted(success: true)
            return
        }
        scheduleBackgroundRefresh()
        let work = Task { @MainActor [weak self] in
            guard let self else {
                task.setTaskCompleted(success: false)
                return
            }
            do {
                _ = try await self.syncForeground()
                task.setTaskCompleted(success: true)
            } catch {
                task.setTaskCompleted(success: false)
            }
        }
        task.expirationHandler = {
            work.cancel()
        }
    }
    #endif

    private func applyDelta(_ delta: DatebookDeltaPage) {
        for deleted in delta.deletedIDs {
            eventsByID.removeValue(forKey: deleted)
            tasksByID.removeValue(forKey: deleted)
        }
        for event in delta.events {
            eventsByID[event.id] = event
        }
        for series in delta.series {
            for occurrence in series.occurrences {
                eventsByID[occurrence.id] = occurrence
            }
        }
        for task in delta.tasks {
            tasksByID[task.id] = task
        }
        tasks = tasksByID.values.sorted { $0.id < $1.id }
    }

    private func reconcileBindings() {
        let bindings = (try? modelContext?.fetch(FetchDescriptor<VenueBinding>())) ?? []
        let sortedEvents = eventsByID.values.sorted {
            ($0.start.value ?? .distantFuture) < ($1.start.value ?? .distantFuture)
        }
        var nextResolved: [ResolvedDatebookEvent] = []
        var newPrompts = pendingVenuePrompts

        for event in sortedEvents {
            if let binding = bindings.first(where: { $0.matches(event) }), binding.coordinate.isValid {
                nextResolved.append(ResolvedDatebookEvent(
                    event: event,
                    coordinate: binding.coordinate,
                    preferredRackID: binding.preferredRackID,
                    needsVenueBinding: false
                ))
                continue
            }

            if let parsed = parseCoordinate(from: event.locationText), parsed.isValid {
                nextResolved.append(ResolvedDatebookEvent(
                    event: event,
                    coordinate: parsed,
                    preferredRackID: nil,
                    needsVenueBinding: false
                ))
                continue
            }

            nextResolved.append(ResolvedDatebookEvent(
                event: event,
                coordinate: nil,
                preferredRackID: nil,
                needsVenueBinding: true
            ))

            if let prompt = makePromptIfNew(for: event) {
                newPrompts.append(prompt)
            }
        }

        resolvedEvents = nextResolved
        pendingVenuePrompts = newPrompts
    }

    private func makePromptIfNew(for event: DatebookEvent) -> VenueBindingPrompt? {
        let field: VenueMatchField
        let rawText: String
        if let room = event.room?.trimmingCharacters(in: .whitespacesAndNewlines), !room.isEmpty {
            field = .room
            rawText = room
        } else {
            let title = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            field = .title
            rawText = title
        }
        let key = normalizedVenueKey(rawText)
        guard !key.isEmpty, !promptedVenueKeys.contains(key) else { return nil }
        promptedVenueKeys.insert(key)
        return VenueBindingPrompt(event: event, suggestedMatchField: field, suggestedMatchText: rawText)
    }

    private func parseCoordinate(from locationText: String?) -> GeoCoordinate? {
        guard let text = locationText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        let parts = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let lat = Double(parts[0]), let lon = Double(parts[1]) else {
            return nil
        }
        return GeoCoordinate(latitude: lat, longitude: lon)
    }

    private func normalizedVenueKey(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
}
