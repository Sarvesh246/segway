import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

struct DailyItineraryResult: Equatable, Sendable {
    let day: Date
    let itineraryCard: ProposedItineraryCard?
    let cumulativeDailyWh: P3<Double>
    let departureAlert: DepartureAlert?
    let tonightChargingPrompt: P3<String>?
    let scheduleSignature: String
}

protocol LocalNotificationScheduling: Sendable {
    func scheduleGettingReady(id: String, title: String, body: String, at date: Date) async
    func cancel(ids: [String]) async
}

struct SystemNotificationScheduler: LocalNotificationScheduling {
    func scheduleGettingReady(id: String, title: String, body: String, at date: Date) async {
        #if canImport(UserNotifications)
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
        try? await center.add(request)
        #else
        _ = (id, title, body, date)
        #endif
    }

    func cancel(ids: [String]) async {
        #if canImport(UserNotifications)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
        #else
        _ = ids
        #endif
    }
}

@MainActor
final class DatebookItineraryBuilder {
    static let defaultDwellSeconds: TimeInterval = 3_000
    static let notificationPrefix = "com.e3cockpit.gettingready."

    private let planner: MultiStopPlanner
    private let prepModel: DeparturePrepModel
    private let notificationScheduler: any LocalNotificationScheduling
    private let timeZone: TimeZone
    private var lastSignature: String?
    private var lastScheduledNotificationIDs: [String] = []

    init(
        planner: MultiStopPlanner = MultiStopPlanner(),
        prepModel: DeparturePrepModel = DeparturePrepModel(),
        notificationScheduler: any LocalNotificationScheduling = SystemNotificationScheduler(),
        timeZone: TimeZone = .current
    ) {
        self.planner = planner
        self.prepModel = prepModel
        self.notificationScheduler = notificationScheduler
        self.timeZone = timeZone
    }

    func buildDailyItinerary(
        for day: Date,
        events: [ResolvedDatebookEvent],
        origin: P3<GeoCoordinate>,
        chargePercent: P3<Double>,
        mode: RideMode = .drive,
        learning: LearningSnapshot,
        chargingWindows: [ChargingWindow] = [],
        reservePercent: P3<Double> = .estimated(10, confidence: 0, sampleCount: 0),
        tomorrowEvents: [ResolvedDatebookEvent] = [],
        now: Date = Date()
    ) async throws -> DailyItineraryResult {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone

        let dayEvents = events
            .filter { resolved in
                guard let start = resolved.event.start.value,
                      let coord = resolved.coordinate, coord.isValid else { return false }
                return cal.isDate(start, inSameDayAs: day)
            }
            .sorted { ($0.event.start.value ?? .distantFuture) < ($1.event.start.value ?? .distantFuture) }

        let signature = signatureFor(day: day, events: dayEvents, chargePercent: chargePercent.value)
        if signature != lastSignature, !lastScheduledNotificationIDs.isEmpty {
            await notificationScheduler.cancel(ids: lastScheduledNotificationIDs)
            lastScheduledNotificationIDs.removeAll()
        }
        lastSignature = signature

        let evaluation = try await evaluateDay(
            day: day, events: dayEvents, origin: origin,
            chargePercent: chargePercent, mode: mode,
            learning: learning, reservePercent: reservePercent, now: now
        )

        let card: ProposedItineraryCard? = evaluation.map { eval in
            let title = dayEvents.first?.event.title ?? "Daily Schedule"
            return ProposedItineraryCard(title: title, plan: eval.plan, feasibility: eval.feasibility)
        }
        let cumulativeWh = evaluation?.plan.totalEnergyWh ?? .estimated(0, confidence: 0, sampleCount: 0)

        var alert: DepartureAlert? = nil
        if let departureDate = evaluation?.latestDeparture?.value ?? evaluation?.plan.departure.value {
            let computed = prepModel.departureAlert(
                latestDeparture: departureDate,
                prepOverhead: learning.prepOverhead,
                exitOverhead: learning.exitOverhead
            )
            alert = computed
            if let readyAt = computed.startGettingReadyAt.value, readyAt > now {
                let notifID = Self.notificationPrefix + signature
                await notificationScheduler.scheduleGettingReady(
                    id: notifID,
                    title: "Start getting ready",
                    body: "Leave by \(departureDate.formatted(date: .omitted, time: .shortened)) for \(dayEvents.first?.event.title ?? "your next stop").",
                    at: readyAt
                )
                lastScheduledNotificationIDs = [notifID]
            }
        }

        let tomorrowEval = try? await evaluateDay(
            day: cal.date(byAdding: .day, value: 1, to: day) ?? day,
            events: tomorrowEvents.filter { $0.coordinate?.isValid == true },
            origin: origin, chargePercent: chargePercent, mode: mode,
            learning: learning, reservePercent: reservePercent, now: now
        )
        let tomorrowWh = tomorrowEval?.plan.totalEnergyWh ?? cumulativeWh
        let tonightPrompt = buildTonightPrompt(
            tomorrowWh: tomorrowWh,
            chargePercent: chargePercent,
            usableCapacityWh: learning.usableCapacityWh.value ?? 340.0,
            reservePercent: learning.adaptiveReservePercent.value ?? reservePercent.value ?? 10.0,
            chargingWindows: chargingWindows
        )

        return DailyItineraryResult(
            day: day,
            itineraryCard: card,
            cumulativeDailyWh: cumulativeWh,
            departureAlert: alert,
            tonightChargingPrompt: tonightPrompt,
            scheduleSignature: signature
        )
    }

    private func evaluateDay(
        day: Date,
        events: [ResolvedDatebookEvent],
        origin: P3<GeoCoordinate>,
        chargePercent: P3<Double>,
        mode: RideMode,
        learning: LearningSnapshot,
        reservePercent: P3<Double>,
        now: Date
    ) async throws -> PlanEvaluation? {
        guard !events.isEmpty, let originCoord = origin.value, originCoord.isValid else { return nil }
        var stops: [StopNode] = []
        var rules: [UUID: VisitRule] = [:]
        for resolved in events {
            guard let start = resolved.event.start.value, let coord = resolved.coordinate else { continue }
            let dwell = resolved.event.end.value.map { max(300, $0.timeIntervalSince(start)) } ?? Self.defaultDwellSeconds
            let stop = StopNode(
                title: resolved.event.title, coordinate: coord,
                timing: .fixedDeadline(start), dwellDuration: dwell,
                preferredRackID: resolved.preferredRackID
            )
            stops.append(stop)
            rules[stop.id] = VisitRule(
                deadline: .measured(start, at: now), occupiedUntil: nil,
                prep: learning.prepOverhead, lock: .estimated(45, confidence: 0, sampleCount: 0),
                minimumDwell: .measured(dwell, at: now), optionalPriority: nil, substitutes: []
            )
        }
        guard !stops.isEmpty else { return nil }
        let adapter = IntelligenceSnapshotAdapter(snapshot: learning, timeZone: timeZone)
        let energy = adapter.energyInputs(
            mode: .measured(mode, at: now), recovery: .measured(.medium, at: now),
            massKg: .measured(85, at: now), chargePercent: chargePercent,
            fallbackReservePercent: reservePercent
        )
        let costs = ItineraryLocalCosts(origin: originCoord, stops: stops, baselines: learning.baselines)
        let intent = TripIntent(
            id: UUID(), origin: origin,
            earliestStart: .measured(now, at: now),
            requestedStart: .estimated(now, confidence: 0, sampleCount: 0),
            stops: stops, rules: rules, energy: energy, supply: nil
        )
        let frame = PlanningFrame(revision: UUID(), now: now, intent: intent, costs: costs)
        return try await planner.evaluate(frame, learning: adapter)
    }

    private func buildTonightPrompt(
        tomorrowWh: P3<Double>,
        chargePercent: P3<Double>,
        usableCapacityWh: Double,
        reservePercent: Double,
        chargingWindows: [ChargingWindow]
    ) -> P3<String>? {
        guard let neededWh = tomorrowWh.value, neededWh > 0,
              let currentSoC = chargePercent.value else { return nil }
        let enabledTargets = chargingWindows.filter(\.isEnabled).compactMap(\.targetSoCPercent)
        let projectedSoC = max(currentSoC, enabledTargets.max() ?? currentSoC)
        let availableWh = usableCapacityWh * max(0, projectedSoC - reservePercent) / 100.0
        guard availableWh < neededWh else { return nil }
        let requiredSoC = min(100, Int(ceil(reservePercent + (neededWh / max(1, usableCapacityWh)) * 100.0)))
        return .estimated(
            "Plug in tonight to \(requiredSoC)% for tomorrow’s \(Int(neededWh.rounded())) Wh schedule.",
            confidence: 0.8,
            sampleCount: max(1, enabledTargets.count)
        )
    }

    private func signatureFor(day: Date, events: [ResolvedDatebookEvent], chargePercent: Double?) -> String {
        let ids = events.map { "\($0.id)@\($0.event.start.value?.timeIntervalSince1970 ?? 0)" }.joined(separator: "|")
        return "\(Int(day.timeIntervalSince1970 / 86_400)):\(Int((chargePercent ?? -1).rounded())):\(ids)"
    }
}
