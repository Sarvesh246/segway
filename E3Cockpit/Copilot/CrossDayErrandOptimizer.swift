import Foundation

struct ErrandCandidate: Equatable, Identifiable, Sendable {
    var id: String { task.id }
    let task: DatebookTask
    let coordinate: GeoCoordinate
    let preferredRackID: String?
    let dwellSeconds: TimeInterval

    init(
        task: DatebookTask,
        coordinate: GeoCoordinate,
        preferredRackID: String? = nil,
        dwellSeconds: TimeInterval = 600
    ) {
        self.task = task
        self.coordinate = coordinate
        self.preferredRackID = preferredRackID
        self.dwellSeconds = dwellSeconds
    }
}

struct CrossDayErrandPairing: Equatable, Identifiable, Sendable {
    var id: String { "\(task.id)-\(Int(day.timeIntervalSince1970))" }
    let task: DatebookTask
    let day: Date
    let anchorLabel: String
    let extraWh: P3<Double>
    let extraMinutes: P3<Double>
    let summaryText: String
    let updatedPlan: MultiStopPlan?
    var feasibility: FeasibilityResult? = nil
}

struct CrossDayErrandOptimizer: Sendable {
    private let planner: MultiStopPlanner
    private let timeZone: TimeZone

    init(planner: MultiStopPlanner = MultiStopPlanner(), timeZone: TimeZone = .current) {
        self.planner = planner
        self.timeZone = timeZone
    }

    func optimize(
        tasks: [ErrandCandidate],
        dailySchedules: [(day: Date, events: [ResolvedDatebookEvent])],
        origin: P3<GeoCoordinate>,
        chargePercent: P3<Double>,
        mode: RideMode = .drive,
        learning: LearningSnapshot,
        now: Date = Date()
    ) async -> [CrossDayErrandPairing] {
        guard let originCoord = origin.value, originCoord.isValid else { return [] }
        let pending = tasks.filter { !$0.task.isCompleted && $0.coordinate.isValid }
        guard !pending.isEmpty else { return [] }

        var pairings: [CrossDayErrandPairing] = []
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone

        for candidate in pending {
            var bestForTask: CrossDayErrandPairing?
            for schedule in dailySchedules {
                if let due = candidate.task.dueAt.value,
                   cal.startOfDay(for: schedule.day) > cal.startOfDay(for: due) {
                    continue
                }
                let dayEvents = schedule.events
                    .filter { $0.coordinate?.isValid == true && $0.event.start.value != nil }
                    .sorted { ($0.event.start.value ?? .distantFuture) < ($1.event.start.value ?? .distantFuture) }
                guard !dayEvents.isEmpty else { continue }

                if let pairing = await evaluatePairing(
                    candidate: candidate,
                    day: schedule.day,
                    dayEvents: dayEvents,
                    origin: origin,
                    originCoord: originCoord,
                    chargePercent: chargePercent,
                    mode: mode,
                    learning: learning,
                    now: now
                ) {
                    let deltaWh = pairing.extraWh.value ?? .infinity
                    let bestWh = bestForTask?.extraWh.value ?? .infinity
                    if deltaWh < bestWh {
                        bestForTask = pairing
                    }
                }
            }
            if let bestForTask {
                pairings.append(bestForTask)
            }
        }

        return pairings.sorted { ($0.extraWh.value ?? .infinity) < ($1.extraWh.value ?? .infinity) }
    }

    private func evaluatePairing(
        candidate: ErrandCandidate,
        day: Date,
        dayEvents: [ResolvedDatebookEvent],
        origin: P3<GeoCoordinate>,
        originCoord: GeoCoordinate,
        chargePercent: P3<Double>,
        mode: RideMode,
        learning: LearningSnapshot,
        now: Date
    ) async -> CrossDayErrandPairing? {
        let baseStops = stops(from: dayEvents)
        let errandStop = StopNode(
            title: candidate.task.title,
            coordinate: candidate.coordinate,
            timing: .flexibleErrand,
            dwellDuration: candidate.dwellSeconds,
            preferredRackID: candidate.preferredRackID
        )
        let augmentedStops = baseStops + [errandStop]

        guard let baseEval = try? await evaluate(
            stops: baseStops, events: dayEvents, origin: origin, originCoord: originCoord,
            chargePercent: chargePercent, mode: mode, learning: learning, now: now
        ),
              let augEval = try? await evaluate(
                  stops: augmentedStops, events: dayEvents, origin: origin, originCoord: originCoord,
                  chargePercent: chargePercent, mode: mode, learning: learning, now: now
              ),
              augEval.feasibility.status == .feasible,
              let baseWh = baseEval.plan.totalEnergyWh.value,
              let augWh = augEval.plan.totalEnergyWh.value else {
            return nil
        }

        let extraWh = max(0, augWh - baseWh)
        let baseEnd = baseEval.finish.value ?? now
        let augEnd = augEval.finish.value ?? baseEnd
        let extraMin = max(0, (augEnd.timeIntervalSince(baseEnd) - candidate.dwellSeconds) / 60.0)
        let dayName = day.formatted(.dateTime.weekday(.abbreviated))
        let anchor = dayEvents.last?.event.title ?? dayName
        let summary = "\(candidate.task.title) on \(dayName) return leg (+\(Int(extraWh.rounded())) Wh)"

        return CrossDayErrandPairing(
            task: candidate.task,
            day: day,
            anchorLabel: anchor,
            extraWh: .estimated(extraWh, confidence: 0.8, sampleCount: 1),
            extraMinutes: .estimated(extraMin, confidence: 0.8, sampleCount: 1),
            summaryText: summary,
            updatedPlan: augEval.plan,
            feasibility: augEval.feasibility
        )
    }

    private func stops(from events: [ResolvedDatebookEvent]) -> [StopNode] {
        events.compactMap { resolved in
            guard let start = resolved.event.start.value, let coord = resolved.coordinate else { return nil }
            let dwell = resolved.event.end.value.map { max(300, $0.timeIntervalSince(start)) } ?? 3_000
            return StopNode(
                title: resolved.event.title, coordinate: coord,
                timing: .fixedDeadline(start), dwellDuration: dwell,
                preferredRackID: resolved.preferredRackID
            )
        }
    }

    private func evaluate(
        stops: [StopNode],
        events: [ResolvedDatebookEvent],
        origin: P3<GeoCoordinate>,
        originCoord: GeoCoordinate,
        chargePercent: P3<Double>,
        mode: RideMode,
        learning: LearningSnapshot,
        now: Date
    ) async throws -> PlanEvaluation {
        var rules: [UUID: VisitRule] = [:]
        for stop in stops {
            let deadline: P3<Date>? = switch stop.timing {
            case .fixedDeadline(let d): .measured(d, at: now)
            case .flexibleErrand: nil
            }
            rules[stop.id] = VisitRule(
                deadline: deadline, occupiedUntil: nil,
                prep: learning.prepOverhead, lock: .estimated(45, confidence: 0, sampleCount: 0),
                minimumDwell: .measured(stop.dwellDuration, at: now),
                optionalPriority: deadline == nil ? 1 : nil, substitutes: []
            )
        }
        let adapter = IntelligenceSnapshotAdapter(snapshot: learning, timeZone: timeZone)
        let energy = adapter.energyInputs(
            mode: .measured(mode, at: now), recovery: .measured(.medium, at: now),
            massKg: .measured(85, at: now), chargePercent: chargePercent,
            fallbackReservePercent: learning.adaptiveReservePercent
        )
        let costs = ItineraryLocalCosts(origin: originCoord, stops: stops, baselines: learning.baselines)
        let intent = TripIntent(
            id: UUID(), origin: origin,
            earliestStart: .measured(now, at: now),
            requestedStart: .estimated(now, confidence: 0, sampleCount: 0),
            stops: stops, rules: rules, energy: energy, supply: nil
        )
        return try await planner.evaluate(PlanningFrame(revision: UUID(), now: now, intent: intent, costs: costs), learning: adapter)
    }
}
