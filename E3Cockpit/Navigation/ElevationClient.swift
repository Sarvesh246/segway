import Foundation

actor ElevationClient: ElevationProviding {
    private static let gridVersion = 1
    private static let openMeteoTTL: TimeInterval = 365 * 86_400

    private let googleAPIKey: String
    private let quotaGate: NavigationQuotaGate
    private let store: any ElevationGridStoring
    private let datasetRevision: String
    private let clock: NavigationClock
    private var cells: [ElevationCellKey: HeightSample]

    init(googleAPIKey: String = "",
         quotaGate: NavigationQuotaGate,
         store: any ElevationGridStoring = FileElevationGridStore(),
         datasetRevision: String = "copernicus-v1",
         clock: @escaping NavigationClock = { Date() }) {
        self.googleAPIKey = googleAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.quotaGate = quotaGate
        self.store = store
        self.datasetRevision = datasetRevision
        self.clock = clock
        self.cells = store.load(revision: datasetRevision)
    }

    func seedCampusDEM(_ samples: [(coordinate: GeoCoordinate, meters: Double)], revision: String? = nil) {
        let rev = revision ?? datasetRevision
        let now = clock()
        for item in samples where item.coordinate.isValid && item.meters.isFinite {
            let g = SpatialGrid.key(for: item.coordinate, cellMeters: 25)
            let key = cellKey(g, source: .campusDEM, revision: rev)
            cells[key] = HeightSample(meters: item.meters, source: .campusDEM, fetchedAt: now)
        }
        store.save(cells, revision: datasetRevision)
    }

    func profile(polyline: [GeoCoordinate]) async throws -> [Station] {
        try Task.checkCancellation()
        guard let sampled = PolylineCodec.sample75m(polyline: polyline) else {
            throw NavigationFailure.invalidInput
        }
        let now = clock()
        let gridKeys = sampled.samples.map { SpatialGrid.key(for: $0.point, cellMeters: 25) }

        if let stations = resolveComplete(samples: sampled.samples, gridKeys: gridKeys, source: .campusDEM, now: now) {
            return stations
        }
        if let stations = resolveComplete(samples: sampled.samples, gridKeys: gridKeys, source: .openMeteo, now: now) {
            return stations
        }

        let canUseGoogle = !googleAPIKey.isEmpty && !googleAPIKey.hasPrefix("$(")
        if canUseGoogle {
            do {
                let heights = try await fetchGoogle(points: sampled.samples.map(\.point))
                return sampled.samples.enumerated().map { idx, item in
                    let sample = HeightSample(meters: heights[idx], source: .google, fetchedAt: now)
                    return Station(point: item.point, alongMeters: item.alongMeters,
                                   height: .estimated(sample, confidence: 0, sampleCount: 0))
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch NavigationFailure.quota, NavigationFailure.denied {
                // Fall through to Open-Meteo missing cell fill.
            } catch {
                return unavailableStations(samples: sampled.samples, reason: "Elevation unavailable")
            }
        }

        return try await fillMissingWithOpenMeteo(samples: sampled.samples, gridKeys: gridKeys, now: now)
    }

    private func resolveComplete(samples: [(point: GeoCoordinate, alongMeters: Double)],
                                 gridKeys: [SpatialGrid.Key],
                                 source: ContextSource, now: Date) -> [Station]? {
        var resolved: [HeightSample] = []
        resolved.reserveCapacity(samples.count)
        for g in gridKeys {
            let key = cellKey(g, source: source, revision: datasetRevision)
            guard let sample = cells[key] else { return nil }
            if source == .openMeteo, now.timeIntervalSince(sample.fetchedAt) >= Self.openMeteoTTL { return nil }
            resolved.append(sample)
        }
        return samples.enumerated().map { idx, item in
            Station(point: item.point, alongMeters: item.alongMeters,
                    height: .estimated(resolved[idx], confidence: 0, sampleCount: 0))
        }
    }

    private func fetchGoogle(points: [GeoCoordinate]) async throws -> [Double] {
        guard !points.isEmpty, points.count <= 150 else { throw NavigationFailure.invalidInput }
        let locations = points.map { "\(POSIXFormatting.decimal($0.latitude)),\(POSIXFormatting.decimal($0.longitude))" }
            .joined(separator: "|")
        var comps = URLComponents(string: "https://maps.googleapis.com/maps/api/elevation/json")!
        comps.queryItems = [
            URLQueryItem(name: "locations", value: locations),
            URLQueryItem(name: "key", value: googleAPIKey)
        ]
        guard let url = comps.url else { throw NavigationFailure.invalidInput }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.httpMethod = "GET"

        let resp = try await quotaGate.execute(
            service: .googleElevation, operation: "elevation", normalizedInput: locations,
            credentialScope: googleAPIKey, units: 1) { [req] in req }
        if resp.statusCode == 401 || resp.statusCode == 403 { throw NavigationFailure.denied }
        guard (200...299).contains(resp.statusCode) else { throw NavigationFailure.offline }

        switch ElevationCodecs.parseGoogle(resp.data, expectedCoordinates: points) {
        case .ok(let heights): return heights
        case .overQueryLimit: throw NavigationFailure.quota
        case .denied: throw NavigationFailure.denied
        case .malformed: throw NavigationFailure.malformed
        }
    }

    private func fillMissingWithOpenMeteo(samples: [(point: GeoCoordinate, alongMeters: Double)],
                                          gridKeys: [SpatialGrid.Key], now: Date) async throws -> [Station] {
        var missingOrdered: [SpatialGrid.Key] = []
        var seenMissing: Set<SpatialGrid.Key> = []
        for g in gridKeys {
            let key = cellKey(g, source: .openMeteo, revision: datasetRevision)
            let cached = cells[key]
            let valid = cached.map { now.timeIntervalSince($0.fetchedAt) < Self.openMeteoTTL } ?? false
            if !valid && seenMissing.insert(g).inserted { missingOrdered.append(g) }
        }

        if !missingOrdered.isEmpty {
            for start in stride(from: 0, to: missingOrdered.count, by: 100) {
                try Task.checkCancellation()
                let end = min(start + 100, missingOrdered.count)
                let batch = Array(missingOrdered[start..<end])
                let centers = batch.map { SpatialGrid.center(for: $0, cellMeters: 25) }
                let lats = centers.map { POSIXFormatting.decimal($0.latitude) }.joined(separator: ",")
                let lons = centers.map { POSIXFormatting.decimal($0.longitude) }.joined(separator: ",")
                var comps = URLComponents(string: "https://api.open-meteo.com/v1/elevation")!
                comps.queryItems = [
                    URLQueryItem(name: "latitude", value: lats),
                    URLQueryItem(name: "longitude", value: lons)
                ]
                guard let url = comps.url else { throw NavigationFailure.invalidInput }
                var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
                req.httpMethod = "GET"
                do {
                    let resp = try await quotaGate.execute(
                        service: .openMeteo, operation: "elevation", normalizedInput: "\(lats)|\(lons)",
                        credentialScope: "keyless", units: batch.count) { [req] in req }
                    guard (200...299).contains(resp.statusCode) else { continue }
                    let heights = try ElevationCodecs.parseOpenMeteo(resp.data, expectedCount: batch.count)
                    for (idx, g) in batch.enumerated() {
                        let key = cellKey(g, source: .openMeteo, revision: datasetRevision)
                        cells[key] = HeightSample(meters: heights[idx], source: .openMeteo, fetchedAt: now)
                    }
                    store.save(cells, revision: datasetRevision)
                } catch is CancellationError {
                    throw CancellationError()
                } catch NavigationFailure.quota {
                    break
                } catch {
                    continue
                }
            }
        }

        return samples.enumerated().map { idx, item in
            let key = cellKey(gridKeys[idx], source: .openMeteo, revision: datasetRevision)
            if let sample = cells[key], now.timeIntervalSince(sample.fetchedAt) < Self.openMeteoTTL {
                return Station(point: item.point, alongMeters: item.alongMeters,
                               height: .estimated(sample, confidence: 0, sampleCount: 0))
            }
            return Station(point: item.point, alongMeters: item.alongMeters,
                           height: .unavailable(reason: "Elevation unavailable"))
        }
    }

    private func unavailableStations(samples: [(point: GeoCoordinate, alongMeters: Double)], reason: String) -> [Station] {
        samples.map { Station(point: $0.point, alongMeters: $0.alongMeters, height: .unavailable(reason: reason)) }
    }

    private func cellKey(_ g: SpatialGrid.Key, source: ContextSource, revision: String) -> ElevationCellKey {
        ElevationCellKey(gridVersion: Self.gridVersion, datasetRevision: revision,
                         source: source, row: g.row, column: g.column)
    }
}
