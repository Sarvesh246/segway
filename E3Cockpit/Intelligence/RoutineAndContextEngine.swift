import Foundation

enum DayPattern: String, Codable, Sendable {
    case weekday
    case weekend
    case mixed
}

struct ContextualSuggestion: Identifiable, Equatable, Sendable {
    let id: UUID
    let routine: LearnedRoutine
    let score: Double
    let confidence: Double
}

struct RoutineAndContextEngine: Sendable {
    static let matchToleranceMinutes = 30
    static let circularAlpha = 0.25
    static let promotionMinSamples = 3
    static let timeWeight = 0.5
    static let dayWeight = 0.3
    static let purposeWeight = 0.2

    func recordDeparture(
        at date: Date,
        timeZone: TimeZone,
        templateID: UUID?,
        name: String,
        routines: inout [LearnedRoutine]
    ) {
        let (weekday, minuteOfDay) = localComponents(for: date, timeZone: timeZone)
        if let idx = matchingRoutineIndex(
            weekday: weekday,
            minuteOfDay: minuteOfDay,
            templateID: templateID,
            in: routines
        ) {
            var existing = routines[idx]
            if !existing.weekdays.contains(weekday) { existing.weekdays.append(weekday) }
            let prevMin = existing.typicalDepartureMinuteOfDay.value ?? minuteOfDay
            let prevCount: Int = {
                if case .estimated(_, let n) = existing.typicalDepartureMinuteOfDay.provenance { return n }
                return 0
            }()
            let nextMin = circularEMA(current: prevMin, observed: minuteOfDay, alpha: Self.circularAlpha)
            let nextCount = prevCount + 1
            existing.typicalDepartureMinuteOfDay = .estimated(
                nextMin,
                confidence: Double(nextCount) / Double(nextCount + 5),
                sampleCount: nextCount
            )
            if existing.templateID == nil { existing.templateID = templateID }
            routines[idx] = existing
        } else {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = trimmed.isEmpty ? "Routine" : trimmed
            routines.append(
                LearnedRoutine(
                    name: label,
                    templateID: templateID,
                    weekdays: [weekday],
                    timeZoneID: timeZone.identifier,
                    typicalDepartureMinuteOfDay: .estimated(minuteOfDay, confidence: 1.0 / 6.0, sampleCount: 1)
                )
            )
        }
    }

    func suggestions(
        at date: Date,
        timeZone: TimeZone,
        context: TripContext,
        routines: [LearnedRoutine],
        dismissedIDs: Set<UUID> = []
    ) -> [ContextualSuggestion] {
        let (weekday, minuteOfDay) = localComponents(for: date, timeZone: timeZone)
        return routines.compactMap { routine -> ContextualSuggestion? in
            guard !dismissedIDs.contains(routine.id) else { return nil }
            guard case .estimated(let conf, let n) = routine.typicalDepartureMinuteOfDay.provenance,
                  n >= Self.promotionMinSamples,
                  let typicalMinute = routine.typicalDepartureMinuteOfDay.value else { return nil }
            let deltaMin = Double(circularMinuteDistance(minuteOfDay, typicalMinute))
            let timeScore = exp(-(deltaMin * deltaMin) / (2.0 * 30.0 * 30.0))
            let dayMatch = routine.weekdays.contains(weekday) ? 1.0 : 0.0
            let purposeMatch: Double = {
                if let ctxTemplate = context.templateID, routine.templateID == ctxTemplate { return 1.0 }
                if context.purpose != nil { return 0.5 }
                return 0.0
            }()
            let score = Self.timeWeight * timeScore + Self.dayWeight * dayMatch + Self.purposeWeight * purposeMatch
            return ContextualSuggestion(id: routine.id, routine: routine, score: score, confidence: conf)
        }
        .sorted { $0.score > $1.score }
    }

    func dayPattern(for routine: LearnedRoutine) -> DayPattern {
        let weekendDays: Set<TripWeekday> = [.saturday, .sunday]
        let hasWeekday = routine.weekdays.contains { !weekendDays.contains($0) }
        let hasWeekend = routine.weekdays.contains { weekendDays.contains($0) }
        switch (hasWeekday, hasWeekend) {
        case (true, false): return .weekday
        case (false, true): return .weekend
        default: return .mixed
        }
    }

    func classifyContext(
        at date: Date,
        timeZone: TimeZone,
        templateID: UUID?,
        routines: [LearnedRoutine],
        hasCalendarEvent: Bool = false
    ) -> TripContext {
        if hasCalendarEvent {
            return TripContext(purpose: .classTrip, templateID: templateID)
        }
        let (weekday, minuteOfDay) = localComponents(for: date, timeZone: timeZone)
        if let matched = routines.first(where: { routine in
            guard routine.weekdays.contains(weekday),
                  let typical = routine.typicalDepartureMinuteOfDay.value else { return false }
            return circularMinuteDistance(minuteOfDay, typical) <= Self.matchToleranceMinutes
        }) {
            return TripContext(purpose: .commute, templateID: matched.templateID ?? templateID)
        }
        let isWeekend = (weekday == .saturday || weekday == .sunday)
        let hour = minuteOfDay / 60
        let isRushHour = !isWeekend && ((7...9).contains(hour) || (16...18).contains(hour))
        return TripContext(purpose: isRushHour ? .commute : (isWeekend ? .leisure : .errand), templateID: templateID)
    }

    func dismissSuggestion(id: UUID, dismissedIDs: inout Set<UUID>) {
        dismissedIDs.insert(id)
    }

    @discardableResult
    func editRoutine(
        id: UUID,
        name: String? = nil,
        weekdays: [TripWeekday]? = nil,
        departureMinuteOfDay: Int? = nil,
        routines: inout [LearnedRoutine]
    ) -> Bool {
        guard let idx = routines.firstIndex(where: { $0.id == id }) else { return false }
        if let name {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { routines[idx].name = trimmed }
        }
        if let weekdays, !weekdays.isEmpty {
            routines[idx].weekdays = weekdays
        }
        if let minute = departureMinuteOfDay {
            let clamped = ((minute % 1_440) + 1_440) % 1_440
            let prev = routines[idx].typicalDepartureMinuteOfDay.provenance
            let conf: Double
            let count: Int
            if case .estimated(let c, let n) = prev { conf = c; count = n } else { conf = 0.5; count = 1 }
            routines[idx].typicalDepartureMinuteOfDay = .estimated(clamped, confidence: conf, sampleCount: count)
        }
        return true
    }

    private func matchingRoutineIndex(
        weekday: TripWeekday,
        minuteOfDay: Int,
        templateID: UUID?,
        in routines: [LearnedRoutine]
    ) -> Int? {
        if let templateID, let idx = routines.firstIndex(where: { $0.templateID == templateID }) {
            return idx
        }
        return routines.firstIndex { routine in
            guard routine.weekdays.contains(weekday),
                  let typical = routine.typicalDepartureMinuteOfDay.value else { return false }
            return circularMinuteDistance(minuteOfDay, typical) <= Self.matchToleranceMinutes
        }
    }

    private func localComponents(for date: Date, timeZone: TimeZone) -> (TripWeekday, Int) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let rawWeekday = cal.component(.weekday, from: date)
        let weekday: TripWeekday = switch rawWeekday {
        case 1: .sunday; case 2: .monday; case 3: .tuesday; case 4: .wednesday
        case 5: .thursday; case 6: .friday; default: .saturday
        }
        let minuteOfDay = cal.component(.hour, from: date) * 60 + cal.component(.minute, from: date)
        return (weekday, minuteOfDay)
    }

    private func circularMinuteDistance(_ a: Int, _ b: Int) -> Int {
        let diff = abs(a - b) % 1_440
        return min(diff, 1_440 - diff)
    }

    private func circularEMA(current: Int, observed: Int, alpha: Double) -> Int {
        var delta = observed - current
        if delta > 720 { delta -= 1_440 }
        if delta < -720 { delta += 1_440 }
        let updated = Int((Double(current) + alpha * Double(delta)).rounded()) % 1_440
        return updated < 0 ? updated + 1_440 : updated
    }
}
