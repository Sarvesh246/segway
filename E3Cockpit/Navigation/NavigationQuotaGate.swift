import Foundation

actor NavigationQuotaGate {
    /// One gate for every paid request in the app, so caps and circuit breaking are shared.
    static let shared = NavigationQuotaGate(budgets: [
        .googleRoutes: .init(dailyCap: 300, monthlyCap: 5_000),
        .googlePlaces: .init(dailyCap: 150, monthlyCap: 3_000),
        .googleWeather: .init(dailyCap: 100, monthlyCap: 2_000),
        .googleElevation: .init(dailyCap: 100, monthlyCap: 2_000)
    ])

    private struct FlightKey: Hashable {
        let service: QuotaService
        let operation: String
        let normalizedInput: String
        let pageToken: String
        let credentialScope: String
    }

    private final class InFlight {
        var subscribers: [UUID: CheckedContinuation<NavigationHTTPResponse, Error>] = [:]
        var task: Task<Void, Never>?
        let units: Int
        init(units: Int) { self.units = units }
    }

    private let transport: NavigationTransport
    private let clock: NavigationClock
    private let store: any QuotaPersisting
    private var budgets: [QuotaService: GoogleServiceBudget]
    private var state: QuotaPersistedState
    private var flights: [FlightKey: InFlight] = [:]

    init(budgets: [QuotaService: GoogleServiceBudget] = [:],
         clock: @escaping NavigationClock = { Date() },
         store: any QuotaPersisting = UserDefaultsQuotaStore(),
         transport: NavigationTransport? = nil) {
        self.budgets = budgets
        self.clock = clock
        self.store = store
        self.transport = transport ?? EphemeralNavigationTransport.make()
        if let data = store.load(), let decoded = try? JSONDecoder().decode(QuotaPersistedState.self, from: data) {
            self.state = decoded
        } else {
            self.state = QuotaPersistedState()
        }
    }

    func updateBudgets(_ updated: [QuotaService: GoogleServiceBudget]) {
        budgets = updated
    }

    func isCircuitOpen(for service: QuotaService) -> Bool {
        let now = clock()
        state.rollover(now)
        if let until = state.cooldownUntil[service], until > now { return true }
        if service == .openMeteo { return state.openMeteoRemaining(now) <= 0 }
        let budget = budgets[service] ?? .disabled
        guard budget.dailyCap > 0, budget.monthlyCap > 0 else { return true }
        return state.dayCounts[service, default: 0] >= budget.dailyCap
            || state.monthCounts[service, default: 0] >= budget.monthlyCap
    }

    func execute(service: QuotaService, operation: String, normalizedInput: String,
                 pageToken: String = "", credentialScope: String, units: Int = 1,
                 makeRequest: @Sendable () throws -> URLRequest) async throws -> NavigationHTTPResponse {
        try Task.checkCancellation()
        let key = FlightKey(service: service, operation: operation, normalizedInput: normalizedInput,
                            pageToken: pageToken, credentialScope: credentialScope)
        let id = UUID()
        let response: NavigationHTTPResponse = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { subscriber in
                if let existing = flights[key] {
                    existing.subscribers[id] = subscriber
                    return
                }
                do {
                    let request = try makeRequest()
                    try reserve(service: service, units: max(1, units))
                    let flight = InFlight(units: max(1, units))
                    flight.subscribers[id] = subscriber
                    flights[key] = flight
                    flight.task = Task {
                        let result: Result<NavigationHTTPResponse, Error>
                        do {
                            let response = try await transport(request)
                            if response.statusCode == 429 || hasQuotaMarker(response.data) {
                                tripCircuit(for: service, until: parseRetryAfter(response.header("Retry-After"), now: clock()))
                                result = .failure(NavigationFailure.quota)
                            } else {
                                // Rejected credentials aren't billed.
                                if response.statusCode == 401 || response.statusCode == 403 {
                                    refund(service: service, units: flight.units)
                                }
                                result = .success(response)
                            }
                        } catch is CancellationError {
                            result = .failure(CancellationError())
                        } catch {
                            if flights[key] === flight { refund(service: service, units: flight.units) }
                            result = .failure((error as? NavigationFailure) ?? .offline)
                        }
                        guard flights[key] === flight else { return }
                        flights[key] = nil
                        for waiting in flight.subscribers.values { waiting.resume(with: result) }
                    }
                } catch {
                    subscriber.resume(throwing: error)
                }
            }
        } onCancel: {
            Task { await self.cancelSubscriber(key: key, id: id) }
        }
        try Task.checkCancellation()
        return response
    }

    func tripCircuit(for service: QuotaService, until date: Date? = nil) {
        let now = clock()
        // Honour the server's Retry-After, within one second to one day.
        let until = date.map { min(max($0, now.addingTimeInterval(1)), now.addingTimeInterval(86_400)) }
        state.cooldownUntil[service] = until ?? now.addingTimeInterval(900)
        persist()
    }

    private func cancelSubscriber(key: FlightKey, id: UUID) {
        guard let flight = flights[key], let waiting = flight.subscribers.removeValue(forKey: id) else { return }
        waiting.resume(throwing: CancellationError())
        if flight.subscribers.isEmpty {
            flight.task?.cancel()
            flights[key] = nil
            refund(service: key.service, units: flight.units)
        }
    }

    /// Returns units for requests that never reached a billable response. Open-Meteo keeps its
    /// rate-limit stamps because those count attempts.
    private func refund(service: QuotaService, units: Int) {
        guard service != .openMeteo else { return }
        state.rollover(clock())
        state.dayCounts[service] = max(0, state.dayCounts[service, default: 0] - units)
        state.monthCounts[service] = max(0, state.monthCounts[service, default: 0] - units)
        persist()
    }

    private func reserve(service: QuotaService, units: Int) throws {
        let now = clock()
        state.rollover(now)
        if let until = state.cooldownUntil[service], until > now { throw NavigationFailure.quota }
        if service == .openMeteo {
            guard state.openMeteoRemaining(now) >= units else { throw NavigationFailure.quota }
            let stamps = Array(repeating: now, count: units)
            state.minuteTimestamps.append(contentsOf: stamps)
            state.hourTimestamps.append(contentsOf: stamps)
            state.dayCounts[.openMeteo, default: 0] += units
            persist()
            return
        }
        let budget = budgets[service] ?? .disabled
        guard budget.dailyCap > 0, budget.monthlyCap > 0 else { throw NavigationFailure.quota }
        let d = state.dayCounts[service, default: 0]
        let m = state.monthCounts[service, default: 0]
        guard d + units <= budget.dailyCap, m + units <= budget.monthlyCap else {
            state.cooldownUntil[service] = d + units > budget.dailyCap ? nextBillingDay(after: now) : nextBillingMonth(after: now)
            persist()
            throw NavigationFailure.quota
        }
        state.dayCounts[service] = d + units
        state.monthCounts[service] = m + units
        persist()
    }

    private func hasQuotaMarker(_ data: Data) -> Bool {
        guard let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return false }
        if let status = body["status"] as? String,
           status == "OVER_QUERY_LIMIT" || status == "OVER_DAILY_LIMIT" { return true }
        guard let error = body["error"] as? [String: Any] else { return false }
        if error["status"] as? String == "RESOURCE_EXHAUSTED" { return true }
        let reasons = ["quotaExceeded", "dailyLimitExceeded", "rateLimitExceeded",
                       "QUOTA_EXCEEDED", "RATE_LIMIT_EXCEEDED"]
        let details = (error["details"] as? [[String: Any]] ?? []) + (error["errors"] as? [[String: Any]] ?? [])
        return details.compactMap { $0["reason"] as? String }.contains { reasons.contains($0) }
    }

    private func parseRetryAfter(_ raw: String?, now: Date) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let seconds = Double(raw), seconds.isFinite, seconds > 0 { return now.addingTimeInterval(seconds) }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return fmt.date(from: raw)
    }

    /// Google quotas reset at midnight Pacific time.
    private func nextBillingDay(after date: Date) -> Date {
        let cal = QuotaPersistedState.billingCalendar
        return cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: date)) ?? date.addingTimeInterval(86400)
    }

    private func nextBillingMonth(after date: Date) -> Date {
        let cal = QuotaPersistedState.billingCalendar
        let start = cal.date(from: cal.dateComponents([.year, .month], from: date)) ?? date
        return cal.date(byAdding: .month, value: 1, to: start) ?? date.addingTimeInterval(2_592_000)
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(state) { store.save(data) }
    }
}
