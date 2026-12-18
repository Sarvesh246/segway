import Foundation

enum QuotaService: String, Codable, Hashable, Sendable {
    case googleWeather, googleElevation, googleRoutes, googlePlaces, openMeteo
}

struct GoogleServiceBudget: Codable, Equatable, Sendable {
    var dailyCap: Int
    var monthlyCap: Int
    static let disabled = GoogleServiceBudget(dailyCap: 0, monthlyCap: 0)
}

protocol QuotaPersisting: Sendable {
    func load() -> Data?
    func save(_ data: Data)
}

struct UserDefaultsQuotaStore: QuotaPersisting {
    private let suiteName: String?
    private let key = "com.e3cockpit.navigation.quota.v1"

    init(suiteName: String? = nil) { self.suiteName = suiteName }

    func load() -> Data? {
        (suiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard).data(forKey: key)
    }

    func save(_ data: Data) {
        (suiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard).set(data, forKey: key)
    }
}

struct QuotaPersistedState: Codable, Sendable {
    var dayKey: String = ""
    var monthKey: String = ""
    var dayCounts: [QuotaService: Int] = [:]
    var monthCounts: [QuotaService: Int] = [:]
    var cooldownUntil: [QuotaService: Date] = [:]
    var minuteTimestamps: [Date] = []
    var hourTimestamps: [Date] = []

    static let billingCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
        return cal
    }()

    mutating func rollover(_ now: Date) {
        let cal = Self.billingCalendar
        let c = cal.dateComponents([.year, .month, .day], from: now)
        let dKey = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        let mKey = String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
        if dayKey != dKey { dayKey = dKey; dayCounts.removeAll() }
        if monthKey != mKey { monthKey = mKey; monthCounts.removeAll() }
    }

    mutating func openMeteoRemaining(_ now: Date) -> Int {
        minuteTimestamps.removeAll { now.timeIntervalSince($0) >= 60 }
        hourTimestamps.removeAll { now.timeIntervalSince($0) >= 3600 }
        return min(500 - minuteTimestamps.count, 4000 - hourTimestamps.count, 9000 - dayCounts[.openMeteo, default: 0])
    }
}

private final class EphemeralRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

enum EphemeralNavigationTransport {
    static func make() -> NavigationTransport {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 10
        let session = URLSession(configuration: config, delegate: EphemeralRedirectGuard(), delegateQueue: nil)
        return { request in
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            var headers: [String: String] = [:]
            if let raw = http?.allHeaderFields {
                for (k, v) in raw { headers[String(describing: k)] = String(describing: v) }
            }
            return NavigationHTTPResponse(data: data, statusCode: http?.statusCode ?? 0, headers: headers)
        }
    }
}
