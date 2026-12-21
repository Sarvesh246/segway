import Foundation

actor ScooterRouter: ScooterRouting {
    private let googleAPIKey: String
    private let quotaGate: NavigationQuotaGate
    private let weatherProvider: any WeatherProviding
    private let elevationProvider: any ElevationProviding
    private let energyPredictor: any EnergyPredicting
    private let energyLearning: (any EnergyLearning)?
    private let clock: NavigationClock

    init(googleAPIKey: String = "",
         quotaGate: NavigationQuotaGate,
         weatherProvider: any WeatherProviding,
         elevationProvider: any ElevationProviding,
         energyPredictor: any EnergyPredicting,
         energyLearning: (any EnergyLearning)? = nil,
         clock: @escaping NavigationClock = { Date() }) {
        self.googleAPIKey = googleAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.quotaGate = quotaGate
        self.weatherProvider = weatherProvider
        self.elevationProvider = elevationProvider
        self.energyPredictor = energyPredictor
        self.energyLearning = energyLearning
        self.clock = clock
    }

    func choices(for query: RouteQuery) async throws -> [RouteChoice] {
        try Task.checkCancellation()
        guard query.origin.isValid, query.rack.coordinate.isValid, query.entrance.isValid,
              query.origin != query.rack.coordinate else {
            throw NavigationFailure.invalidInput
        }
        guard !googleAPIKey.isEmpty, !googleAPIKey.hasPrefix("$(") else {
            throw NavigationFailure.missingKey
        }

        let now = clock()
        // Cycling only: a walking path must never be offered as a scooter route.
        let accessRoutes = try await fetchRoutes(from: query.origin, to: query.rack.coordinate, mode: "BICYCLE", kind: .bicycle, now: now)
        if accessRoutes.isEmpty { throw NavigationFailure.noRoute }

        let fastestWalk: RouteLeg?
        if query.rack.coordinate == query.entrance {
            fastestWalk = nil
        } else {
            let walks = try await fetchRoutes(from: query.rack.coordinate, to: query.entrance, mode: "WALK", kind: .walk, now: now)
            guard let best = walks.min(by: { ($0.leg.seconds.value ?? .infinity) < ($1.leg.seconds.value ?? .infinity) }) else {
                throw NavigationFailure.noRoute
            }
            fastestWalk = best.leg
        }

        // Missing conditions cost the energy estimate, never the route itself.
        let weatherWindow = try? await weatherProvider.weather(at: query.origin)
        let activeZones = CampusGeofenceStore.load()
        var candidates: [(index: Int, access: RouteLeg, walk: RouteLeg?, energy: EnergyReport?,
                          totalSeconds: P3<Double>, totalMeters: P3<Double>, wh: Double?)] = []

        for (idx, item) in accessRoutes.enumerated() {
            try Task.checkCancellation()
            var report: EnergyReport?
            if let weatherWindow, let stations = try? await elevationProvider.profile(polyline: item.leg.points) {
                let trace = RideTrace(
                    stations: stations,
                    meters: item.leg.meters,
                    bicycleSeconds: item.leg.seconds,
                    stopOffsetsMeters: item.stopOffsetsMeters,
                    departure: query.departure,
                    returnDeparture: nil,
                    weather: weatherWindow,
                    polyline: item.leg.points
                )
                report = energyPredictor.predict(trace, inputs: query.energy, learning: energyLearning)
            }
            let rawAccessSec = report?.selected.value?.seconds ?? item.leg.seconds
            let geofencePenalty = CampusGeofenceStore.routePenaltySeconds(for: item.leg.points, zones: activeZones)
            let accessSec = geofencePenalty > 0 ? rawAccessSec.map { $0 + geofencePenalty } : rawAccessSec
            let totalSec = combineSum(accessSec, fastestWalk?.seconds)
            let totalMet = combineSum(item.leg.meters, fastestWalk?.meters)
            let wh: Double? = {
                guard let sel = report?.selected, case .estimated = sel.provenance,
                      let val = sel.value?.wh.value, case .estimated = sel.value?.wh.provenance else { return nil }
                return val
            }()
            candidates.append((idx, item.leg, fastestWalk, report, totalSec, totalMet, wh))
        }

        let bySpeed = candidates.sorted {
            let s0 = $0.totalSeconds.value ?? .infinity, s1 = $1.totalSeconds.value ?? .infinity
            if s0 != s1 { return s0 < s1 }
            let m0 = $0.totalMeters.value ?? .infinity, m1 = $1.totalMeters.value ?? .infinity
            if m0 != m1 { return m0 < m1 }
            return $0.index < $1.index
        }
        let fastestIdx = bySpeed.first?.index
        let shortestIdx = candidates.min {
            let m0 = $0.totalMeters.value ?? .infinity, m1 = $1.totalMeters.value ?? .infinity
            if m0 != m1 { return m0 < m1 }
            let s0 = $0.totalSeconds.value ?? .infinity, s1 = $1.totalSeconds.value ?? .infinity
            if s0 != s1 { return s0 < s1 }
            return $0.index < $1.index
        }?.index

        let allEnergyValid = candidates.allSatisfy { $0.wh != nil }
        let efficientIdx: Int? = allEnergyValid ? candidates.min {
            let e0 = $0.wh ?? .infinity, e1 = $1.wh ?? .infinity
            if e0 != e1 { return e0 < e1 }
            let s0 = $0.totalSeconds.value ?? .infinity, s1 = $1.totalSeconds.value ?? .infinity
            if s0 != s1 { return s0 < s1 }
            let m0 = $0.totalMeters.value ?? .infinity, m1 = $1.totalMeters.value ?? .infinity
            if m0 != m1 { return m0 < m1 }
            return $0.index < $1.index
        }?.index : nil

        let fastestSec = bySpeed.first?.totalSeconds
        let fastestPts = bySpeed.first?.energy?.selected.value?.batteryPoints

        return bySpeed.map { c in
            var ranks: Set<RouteRank> = []
            if c.index == fastestIdx { ranks.insert(.fastest) }
            if c.index == shortestIdx { ranks.insert(.shortest) }
            if c.index == efficientIdx { ranks.insert(.mostEnergyEfficient) }
            let deltaSec = subtract(c.totalSeconds, fastestSec)
            let deltaPts = subtract(c.energy?.selected.value?.batteryPoints, fastestPts)
            return RouteChoice(
                rack: query.rack, access: c.access, walk: c.walk, energy: c.energy, ranks: ranks,
                totalSeconds: c.totalSeconds, totalMeters: c.totalMeters,
                deltaSeconds: deltaSec, deltaBatteryPoints: deltaPts
            )
        }
    }

    private func fetchRoutes(from a: GeoCoordinate, to b: GeoCoordinate,
                             mode: String, kind: PathKind, now: Date) async throws -> [ScooterRouterCodecs.ParsedRoute] {
        let body = try ScooterRouterCodecs.makeRequestBody(origin: a, destination: b, travelMode: mode)
        let norm = "\(POSIXFormatting.decimal(a.latitude)),\(POSIXFormatting.decimal(a.longitude))>\(POSIXFormatting.decimal(b.latitude)),\(POSIXFormatting.decimal(b.longitude))"
        var req = URLRequest(url: URL(string: "https://routes.googleapis.com/directions/v2:computeRoutes")!,
                             cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(googleAPIKey, forHTTPHeaderField: "X-Goog-Api-Key")
        req.setValue(ScooterRouterCodecs.fieldMask, forHTTPHeaderField: "X-Goog-FieldMask")
        req.httpBody = body

        let resp = try await quotaGate.execute(
            service: .googleRoutes, operation: mode, normalizedInput: norm, credentialScope: googleAPIKey) { [req] in req }
        if resp.statusCode == 401 || resp.statusCode == 403 { throw NavigationFailure.denied }
        guard resp.statusCode == 200 else { throw NavigationFailure.offline }
        return try ScooterRouterCodecs.parseRoutes(resp.data, kind: kind, fetchedAt: now)
    }

    private func combineSum(_ a: P3<Double>, _ b: P3<Double>?) -> P3<Double> {
        guard let b else { return a }
        guard let va = a.value, let vb = b.value else { return .unavailable(reason: "Missing leg metric") }
        return energyEstimate(va + vb, from: [a.provenance, b.provenance])
    }

    private func subtract(_ a: P3<Double>?, _ b: P3<Double>?) -> P3<Double> {
        guard let a, let b, let va = a.value, let vb = b.value else {
            return .unavailable(reason: "Comparison unavailable")
        }
        return energyEstimate(va - vb, from: [a.provenance, b.provenance])
    }
}
