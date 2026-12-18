import Foundation

struct DetourSlack: Sendable {
    let timeSeconds: P3<TimeInterval>
    let energyWh: P3<Double>
}

protocol DetourComputing: Sendable {
    func slack(for frame: PlanningFrame, baseline: PlanEvaluation?) async throws -> DetourSlack
    func findDetours(in frame: PlanningFrame, query: DetourQuery) async throws -> [DetourCandidate]
}

struct DetourEngine: DetourComputing {
    private let planner: any MultiStopPlanning
    private let places: any DetourPlacesProviding

    init(
        planner: any MultiStopPlanning = MultiStopPlanner(),
        places: any DetourPlacesProviding = GoogleDetourPlacesClient()
    ) {
        self.planner = planner
        self.places = places
    }

    func slack(for frame: PlanningFrame, baseline: PlanEvaluation? = nil) async throws -> DetourSlack {
        try Task.checkCancellation()
        let eval = if let baseline { baseline } else { try await planner.evaluate(frame) }
        let battery = try PlanningBattery(frame.intent.energy, credit: frame.prechargeWh)

        let timeSlack: P3<TimeInterval>
        if let latest = eval.latestDeparture {
            let ev = PlanningEvidence([latest.provenance, eval.plan.departure.provenance])
            let seconds = latest.value.flatMap { l in eval.plan.departure.value.map { l.timeIntervalSince($0) } }
            timeSlack = ev.value(seconds)
        } else {
            let ev = PlanningEvidence([eval.plan.departure.provenance])
            timeSlack = ev.value(eval.plan.departure.value.map { _ in TimeInterval.greatestFiniteMagnitude })
        }

        var energyEv = battery.evidence
        energyEv.add(battery.reserveEvidence)
        energyEv.add(eval.plan.totalEnergyWh.provenance)
        let availableAboveReserve: Double? = battery.initialWh.flatMap { initial in
            battery.reserveWh.map { initial + battery.chargeCredit - $0 }
        }
        let energySlack = energyEv.value(
            availableAboveReserve.flatMap { avail in eval.plan.totalEnergyWh.value.map { avail - $0 } }
        )
        return DetourSlack(timeSeconds: timeSlack, energyWh: energySlack)
    }

    func findDetours(in input: PlanningFrame, query: DetourQuery) async throws -> [DetourCandidate] {
        try Task.checkCancellation()
        let frame = input.memoizingAccess()
        let baseline = try await planner.evaluate(frame)
        let slack = try await slack(for: frame, baseline: baseline)
        let center = searchCenter(for: frame.intent)
        let existingPlaceIDs = Set(frame.intent.stops.compactMap(\.placeID))

        let rawPlaces = try await places.search(query: query, near: center)
        let filtered = rawPlaces
            .filter { place in
                place.coordinate.isValid && !place.id.isEmpty &&
                !existingPlaceIDs.contains(place.id) &&
                query.category.matches(place.types)
            }
            .sorted { center.distance(to: $0.coordinate) < center.distance(to: $1.coordinate) }
            .prefix(max(1, query.maxCandidates))

        var candidates: [DetourCandidate] = []
        for place in filtered {
            try Task.checkCancellation()
            if let candidate = try await bestInsertion(for: place, in: frame, baseline: baseline,
                                                     slack: slack, query: query) {
                candidates.append(candidate)
            }
        }
        return candidates.sorted { lhs, rhs in
            let lt = lhs.addedDuration.value ?? .infinity
            let rt = rhs.addedDuration.value ?? .infinity
            if lt != rt { return lt < rt }
            return (lhs.addedEnergyWh.value ?? .infinity) < (rhs.addedEnergyWh.value ?? .infinity)
        }
    }

    private func bestInsertion(
        for place: DetourPlace, in frame: PlanningFrame, baseline: PlanEvaluation,
        slack: DetourSlack, query: DetourQuery
    ) async throws -> DetourCandidate? {
        let dwell = max(0, query.dwellDuration)
        let stop = StopNode(title: place.name, coordinate: place.coordinate, placeID: place.id,
                            timing: .flexibleErrand, dwellDuration: dwell)
        let zero = P3<TimeInterval>.estimated(0, confidence: 1, sampleCount: 0)
        let rule = VisitRule(deadline: nil, occupiedUntil: nil, prep: zero, lock: zero,
                             minimumDwell: .estimated(dwell, confidence: 1, sampleCount: 0),
                             optionalPriority: nil, substitutes: [])

        let count = frame.intent.stops.count
        let indices: [Int] = if let fixedIndex = query.insertionIndex, (0...count).contains(fixedIndex) {
            [fixedIndex]
        } else {
            Array(0...count)
        }

        var best: DetourCandidate?
        for idx in indices {
            try Task.checkCancellation()
            var stops = frame.intent.stops
            stops.insert(stop, at: idx)
            var rules = frame.intent.rules
            rules[stop.id] = rule
            let intent = TripIntent(id: frame.intent.id, origin: frame.intent.origin,
                                    earliestStart: frame.intent.earliestStart,
                                    requestedStart: frame.intent.requestedStart,
                                    stops: stops, rules: rules,
                                    energy: frame.intent.energy, supply: frame.intent.supply)
            let candidateFrame = PlanningFrame(revision: UUID(), now: frame.now, intent: intent,
                                               costs: frame.costs, prechargeWh: frame.prechargeWh)
            let eval = try await planner.evaluate(candidateFrame)
            guard eval.feasibility.status == .feasible else { continue }

            // With no planned stops the whole trip to the detour is what gets added.
            let empty = frame.intent.stops.isEmpty
            let startsAt = empty ? eval.plan.departure : baseline.finish
            let baselineWh = empty ? 0 : baseline.plan.totalEnergyWh.value
            let addedDuration = PlanningEvidence([eval.finish.provenance, startsAt.provenance])
                .value(eval.finish.value.flatMap { f in startsAt.value.map { f.timeIntervalSince($0) } })
            let addedEnergy = PlanningEvidence([eval.plan.totalEnergyWh.provenance])
                .value(eval.plan.totalEnergyWh.value.flatMap { e in baselineWh.map { e - $0 } })

            guard fitsSlack(addedDuration: addedDuration.value, addedEnergy: addedEnergy.value, slack: slack) else {
                continue
            }
            let candidate = DetourCandidate(stop: stop, proposedPlan: eval.plan,
                                            addedDuration: addedDuration, addedEnergyWh: addedEnergy,
                                            feasibility: eval.feasibility)
            if let current = best {
                if (addedDuration.value ?? .infinity) < (current.addedDuration.value ?? .infinity) {
                    best = candidate
                }
            } else {
                best = candidate
            }
        }
        return best
    }

    private func fitsSlack(addedDuration: TimeInterval?, addedEnergy: Double?, slack: DetourSlack) -> Bool {
        guard let dt = addedDuration, let de = addedEnergy else { return false }
        if let tSlack = slack.timeSeconds.value, tSlack.isFinite, dt > tSlack { return false }
        if let eSlack = slack.energyWh.value, eSlack.isFinite, de > eSlack { return false }
        return true
    }

    private func searchCenter(for intent: TripIntent) -> GeoCoordinate {
        let coords = ([intent.origin.value].compactMap { $0 } + intent.stops.map(\.coordinate)).filter(\.isValid)
        guard !coords.isEmpty else { return GeoCoordinate(latitude: 0, longitude: 0) }
        let lat = coords.map(\.latitude).reduce(0, +) / Double(coords.count)
        let lon = coords.map(\.longitude).reduce(0, +) / Double(coords.count)
        return GeoCoordinate(latitude: lat, longitude: lon)
    }
}
