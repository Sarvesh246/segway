import Foundation

actor WeatherContextClient: WeatherProviding {
    private struct CacheEntry: Sendable {
        let anchor: GeoCoordinate
        let fetchedAt: Date
        let current: WeatherSample?
        let hourly: [WeatherSample]
    }

    private final class Refresh {
        var task: Task<Void, Never>?
        var subscribers: [UUID: CheckedContinuation<CacheEntry, Error>] = [:]
    }

    private let googleAPIKey: String
    private let quotaGate: NavigationQuotaGate
    private let clock: NavigationClock
    private var cache: [SpatialGrid.Key: CacheEntry] = [:]
    private var refreshes: [SpatialGrid.Key: Refresh] = [:]

    init(googleAPIKey: String = "",
         quotaGate: NavigationQuotaGate,
         clock: @escaping NavigationClock = { Date() }) {
        self.googleAPIKey = googleAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.quotaGate = quotaGate
        self.clock = clock
    }

    func purgeOnBackground() {
        cache.removeAll()
        for refresh in refreshes.values {
            refresh.task?.cancel()
            for waiting in refresh.subscribers.values { waiting.resume(throwing: CancellationError()) }
        }
        refreshes.removeAll()
    }

    func weather(at point: GeoCoordinate) async throws -> WeatherWindow {
        try Task.checkCancellation()
        guard point.isValid else { throw NavigationFailure.invalidInput }
        let now = clock()
        let key = SpatialGrid.key(for: point, cellMeters: 2000)
        purgeExpired(now: now)

        if let entry = cache[key], now.timeIntervalSince(entry.fetchedAt) < 900 {
            return WeatherCodecs.buildWindow(current: entry.current, hourly: entry.hourly,
                                             now: now, staleDate: nil, reason: "Gap in weather forecast")
        }

        let target = cache[key]?.anchor ?? point
        do {
            let entry = try await refresh(key, target: target, now: now)
            let now = clock()
            return WeatherCodecs.buildWindow(current: entry.current, hourly: entry.hourly,
                                             now: now, staleDate: nil, reason: "Gap in weather forecast")
        } catch is CancellationError {
            throw CancellationError()
        } catch NavigationFailure.invalidInput {
            throw NavigationFailure.invalidInput
        } catch {
            let now = clock()
            purgeExpired(now: now)
            if let entry = cache[key], now.timeIntervalSince(entry.fetchedAt) < 3600 {
                return WeatherCodecs.buildWindow(current: entry.current, hourly: entry.hourly,
                                                 now: now, staleDate: entry.fetchedAt, reason: "Stale weather gap")
            }
            return WeatherCodecs.buildWindow(current: nil, hourly: [], now: now,
                                             staleDate: nil, reason: "Weather unavailable")
        }
    }

    private func refresh(_ key: SpatialGrid.Key, target: GeoCoordinate, now: Date) async throws -> CacheEntry {
        let id = UUID()
        let entry: CacheEntry = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { subscriber in
                if let refresh = refreshes[key] {
                    refresh.subscribers[id] = subscriber
                    return
                }
                let refresh = Refresh()
                refresh.subscribers[id] = subscriber
                refreshes[key] = refresh
                refresh.task = Task {
                    let result: Result<CacheEntry, Error>
                    do {
                        result = .success(try await fetchRemote(at: target, now: now))
                    } catch {
                        result = .failure(error)
                    }
                    guard refreshes[key] === refresh else { return }
                    refreshes[key] = nil
                    if case .success(let entry) = result { cache[key] = entry }
                    for waiting in refresh.subscribers.values { waiting.resume(with: result) }
                }
            }
        } onCancel: {
            Task { await self.cancelRefresh(key, subscriber: id) }
        }
        try Task.checkCancellation()
        return entry
    }

    private func cancelRefresh(_ key: SpatialGrid.Key, subscriber: UUID) {
        guard let refresh = refreshes[key], let waiting = refresh.subscribers.removeValue(forKey: subscriber) else { return }
        waiting.resume(throwing: CancellationError())
        if refresh.subscribers.isEmpty {
            refresh.task?.cancel()
            refreshes[key] = nil
        }
    }

    private func purgeExpired(now: Date) {
        cache = cache.filter { now.timeIntervalSince($0.value.fetchedAt) < 3600 }
    }

    private func fetchRemote(at point: GeoCoordinate, now: Date) async throws -> CacheEntry {
        let canUseGoogle = !googleAPIKey.isEmpty && !googleAPIKey.hasPrefix("$(")
        if canUseGoogle {
            do {
                return try await fetchGoogle(at: point, now: now)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A rejected key, offline Google or an odd payload shouldn't leave the ride without weather.
                return try await fetchOpenMeteo(at: point, now: now)
            }
        }
        return try await fetchOpenMeteo(at: point, now: now)
    }

    private func fetchGoogle(at point: GeoCoordinate, now: Date) async throws -> CacheEntry {
        let lat = POSIXFormatting.decimal(point.latitude)
        let lon = POSIXFormatting.decimal(point.longitude)
        let norm = "\(lat),\(lon)"
        let curReq = try makeGoogleRequest(
            path: "/v1/currentConditions:lookup",
            lat: lat, lon: lon, extra: [], mask: WeatherCodecs.currentFieldMask)
        let curResp = try await quotaGate.execute(
            service: .googleWeather, operation: "current", normalizedInput: norm,
            credentialScope: googleAPIKey) { curReq }
        try checkGoogleStatus(curResp)
        let current = try WeatherCodecs.parseGoogleCurrent(curResp.data, fetchedAt: now)

        let h1Req = try makeGoogleRequest(
            path: "/v1/forecast/hours:lookup", lat: lat, lon: lon,
            extra: [URLQueryItem(name: "hours", value: "48"), URLQueryItem(name: "pageSize", value: "24")],
            mask: WeatherCodecs.hourlyFieldMask)
        let h1Resp = try await quotaGate.execute(
            service: .googleWeather, operation: "hourly", normalizedInput: norm,
            credentialScope: googleAPIKey) { h1Req }
        try checkGoogleStatus(h1Resp)
        let page1 = try WeatherCodecs.parseGoogleHourlyPage(h1Resp.data, fetchedAt: now)

        var hours = page1.samples
        if let token = page1.nextPageToken {
            let h2Req = try makeGoogleRequest(
                path: "/v1/forecast/hours:lookup", lat: lat, lon: lon,
                extra: [URLQueryItem(name: "hours", value: "48"),
                        URLQueryItem(name: "pageSize", value: "24"),
                        URLQueryItem(name: "pageToken", value: token)],
                mask: WeatherCodecs.hourlyFieldMask)
            let h2Resp = try await quotaGate.execute(
                service: .googleWeather, operation: "hourly", normalizedInput: norm,
                pageToken: token, credentialScope: googleAPIKey) { h2Req }
            try checkGoogleStatus(h2Resp)
            let page2 = try WeatherCodecs.parseGoogleHourlyPage(h2Resp.data, fetchedAt: now)
            hours.append(contentsOf: page2.samples)
        }
        return CacheEntry(anchor: point, fetchedAt: now, current: current, hourly: hours)
    }

    private func fetchOpenMeteo(at point: GeoCoordinate, now: Date) async throws -> CacheEntry {
        let lat = POSIXFormatting.decimal(point.latitude)
        let lon = POSIXFormatting.decimal(point.longitude)
        var comps = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        comps.queryItems = [
            URLQueryItem(name: "latitude", value: lat),
            URLQueryItem(name: "longitude", value: lon),
            URLQueryItem(name: "current", value: "temperature_2m,wind_speed_10m,wind_direction_10m,precipitation,precipitation_probability"),
            URLQueryItem(name: "hourly", value: "temperature_2m,wind_speed_10m,wind_direction_10m,precipitation,precipitation_probability"),
            URLQueryItem(name: "temperature_unit", value: "fahrenheit"),
            URLQueryItem(name: "wind_speed_unit", value: "mph"),
            URLQueryItem(name: "forecast_hours", value: "48"),
            URLQueryItem(name: "timezone", value: "GMT"),
            URLQueryItem(name: "timeformat", value: "unixtime")
        ]
        guard let url = comps.url else { throw NavigationFailure.invalidInput }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.httpMethod = "GET"
        let resp = try await quotaGate.execute(
            service: .openMeteo, operation: "forecast", normalizedInput: "\(lat),\(lon)",
            credentialScope: "keyless", units: 1) { [req] in req }
        guard (200...299).contains(resp.statusCode) else {
            throw NavigationFailure.offline
        }
        let parsed = try WeatherCodecs.parseOpenMeteo(resp.data, fetchedAt: now)
        return CacheEntry(anchor: point, fetchedAt: now, current: parsed.current, hourly: parsed.hourly)
    }

    private func makeGoogleRequest(path: String, lat: String, lon: String,
                                   extra: [URLQueryItem], mask: String) throws -> URLRequest {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "weather.googleapis.com"
        comps.path = path
        comps.queryItems = [
            URLQueryItem(name: "key", value: googleAPIKey),
            URLQueryItem(name: "location.latitude", value: lat),
            URLQueryItem(name: "location.longitude", value: lon),
            URLQueryItem(name: "unitsSystem", value: "IMPERIAL")
        ] + extra
        comps.percentEncodedQuery = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = comps.url else { throw NavigationFailure.invalidInput }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.httpMethod = "GET"
        req.setValue(mask, forHTTPHeaderField: "X-Goog-FieldMask")
        req.setValue(Bundle.main.bundleIdentifier, forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        return req
    }

    private func checkGoogleStatus(_ resp: NavigationHTTPResponse) throws {
        if resp.statusCode == 401 || resp.statusCode == 403 { throw NavigationFailure.denied }
        guard (200...299).contains(resp.statusCode) else { throw NavigationFailure.offline }
    }
}
