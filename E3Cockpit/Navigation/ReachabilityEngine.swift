import Foundation

struct PathPolygon: Sendable {
    let shell: [GeoCoordinate]
    let holes: [[GeoCoordinate]]
}

struct ReachedSpan: Sendable {
    let arcID: Int
    let fraction: ClosedRange<Double>
    let samples: Int
}

struct EnergyContour: Sendable {
    let polygons: P3<[PathPolygon]>
    let spans: P3<[ReachedSpan]>
    let maximumDistanceMiles, budgetWh, reservePercent: P3<Double>
    let clipped: Bool
}

struct ReachBands: Sendable {
    let conservative, realistic, optimistic: EnergyContour
}

protocol ReachabilityComputing: Sendable {
    func bands(_ frame: PlanningFrame, mode: ReachMode, minimumReserve: P3<Double>?) async throws -> ReachBands
}

struct ReachabilityEngine: ReachabilityComputing {
    func bands(_ frame: PlanningFrame, mode: ReachMode,
               minimumReserve: P3<Double>? = nil) async throws -> ReachBands {
        try Task.checkCancellation()
        let intent = frame.intent
        if let origin = intent.origin.value, !origin.isValid { throw NavigationFailure.invalidInput }
        try validatePlanningDate(intent.requestedStart.value)
        _ = try PlanningBattery(intent.energy)
        let energy = intent.energy
        let floor = energy.reservePercent
        var reserve = floor
        if mode == .reserve {
            try validatePlanningNumber(minimumReserve?.value, in: 0...100)
            if let minimumReserve {
                reserve = PlanningEvidence([floor.provenance, minimumReserve.provenance])
                    .value(floor.value.flatMap { r in minimumReserve.value.map { max(r, $0) } })
            } else {
                reserve = .unavailable(reason: "Minimum reserve required")
            }
        }
        let evidence = PlanningEvidence([energy.usableWh.provenance, energy.chargePercent.provenance,
                                         reserve.provenance])
        let available = energy.usableWh.value.flatMap { capacity in
            energy.chargePercent.value.flatMap { charge in
                reserve.value.map { planningWattHours(capacity: capacity, percent: max(0, charge - $0)) }
            }
        }
        let budget = evidence.value(available)
        guard let wh = budget.value else {
            return uniform(empty(budget, reserve, reason: "Energy budget unavailable"))
        }
        if wh == 0 { return uniform(empty(budget, reserve)) }
        guard intent.origin.value != nil, intent.requestedStart.value != nil, let rideMode = energy.mode.value else {
            return uniform(empty(budget, reserve, reason: "Local origin, departure or mode unavailable"))
        }

        let graph: [PathArc]
        do {
            graph = try frame.costs.arcs(mode: rideMode).sorted { $0.id < $1.id }
        } catch NavigationFailure.offline {
            return uniform(empty(budget, reserve, reason: "Local graph coverage or origin snap unavailable"))
        } catch NavigationFailure.noRoute {
            return uniform(empty(budget, reserve, reason: "Local origin snap unavailable"))
        }
        let incomplete = try validate(graph) || !frame.costs.completeCoverage
        let source = PlanningEvidence([budget.provenance, intent.origin.provenance,
                                       intent.requestedStart.provenance, energy.mode.provenance])
        var contours: [EnergyContour] = []
        var inside = Set<GridCell>()
        for risk in [1.5, 0, -1] {
            let edges = try graph.compactMap { try edge($0, risk: risk) }
            let result = try expand(edges, origin: frame.costs.originNode,
                                    roundTrip: mode == .roundTrip, budget: wh, evidence: source)
            guard inside.isSubset(of: result.grid.cells) else { throw NavigationFailure.malformed }
            inside = result.grid.cells
            if incomplete && result.spans.allSatisfy({ $0.fraction.lowerBound == $0.fraction.upperBound }) {
                contours.append(empty(budget, reserve, reason: "Local graph is incomplete within the energy budget"))
                continue
            }
            let polygons = try result.grid.polygons()
            contours.append(EnergyContour(polygons: result.evidence.value(polygons),
                                          spans: result.evidence.value(result.spans),
                                          maximumDistanceMiles: result.evidence.value(result.miles),
                                          budgetWh: budget, reservePercent: reserve, clipped: incomplete))
        }
        return ReachBands(conservative: contours[0], realistic: contours[1], optimistic: contours[2])
    }

    private func expand(_ edges: [ReachEdge], origin: Int, roundTrip: Bool, budget: Double,
                        evidence: PlanningEvidence) throws -> (
        grid: GridPolygonizer, spans: [ReachedSpan], miles: Double, evidence: PlanningEvidence
    ) {
        let outward = try LocalPathSearch.labels(origin: origin, edges: edges, budget: budget)
        let home = roundTrip ? try LocalPathSearch.labels(origin: origin, edges: edges,
                                                         budget: budget, transposed: true) : nil
        let byID = Dictionary(uniqueKeysWithValues: edges.map { ($0.arc.id, $0) })
        var grid = GridPolygonizer()
        var spans: [ReachedSpan] = []
        var maximum = 0.0
        var evidence = evidence
        for edge in edges {
            try Task.checkCancellation()
            guard let label = outward[edge.arc.tail] else { continue }
            let reverse = edge.arc.reverseID.flatMap { byID[$0] }
            for piece in ContourClipper.pieces(edge: edge, reverse: reverse, outward: label,
                                              home: home, budget: budget) {
                let fraction = piece.span.fraction
                spans.append(piece.span)
                evidence.add(piece.evidence)
                evidence.limitSamples(piece.span.samples)
                maximum = max(maximum, label.meters + fraction.upperBound * edge.meters)
                try ContourClipper.segments(edge.arc.points, in: fraction) { a, b, from, to in
                    try grid.mark(a, b, from: from, to: to)
                }
            }
        }
        // Isolated reachable vertices can have no outgoing span.
        for (node, label) in outward {
            try Task.checkCancellation()
            if let home {
                guard let back = home[node], label.wh + back.wh <= budget else { continue }
                evidence.add(back.evidence)
                evidence.limitSamples(back.samples)
            }
            evidence.add(label.evidence)
            evidence.limitSamples(label.samples)
            maximum = max(maximum, label.meters)
        }
        guard maximum.isFinite else { throw NavigationFailure.invalidInput }
        return (grid, spans, maximum / 1_609.344, evidence)
    }

    private func edge(_ arc: PathArc, risk: Double) throws -> ReachEdge? {
        guard let mean = arc.meanWh.value, let sigma = arc.sigmaWh.value, let meters = arc.meters.value else {
            return nil
        }
        let wh = max(0, mean + risk * sigma)
        try validatePlanningNumber(wh)
        let evidence = PlanningEvidence([arc.meanWh.provenance, arc.sigmaWh.provenance, arc.meters.provenance])
        return ReachEdge(arc: arc, wh: wh, meters: meters, evidence: evidence)
    }

    private func validate(_ graph: [PathArc]) throws -> Bool {
        guard Set(graph.map(\.id)).count == graph.count else { throw NavigationFailure.invalidInput }
        let byID = Dictionary(uniqueKeysWithValues: graph.map { ($0.id, $0) })
        var incomplete = false
        for arc in graph {
            try Task.checkCancellation()
            guard arc.samples >= 0, arc.points.count >= 2, arc.points.allSatisfy(\.isValid) else {
                throw NavigationFailure.invalidInput
            }
            if let reverseID = arc.reverseID {
                guard let reverse = byID[reverseID], reverse.id != arc.id,
                      reverse.head == arc.tail, reverse.tail == arc.head,
                      reverse.points == Array(arc.points.reversed()) else { throw NavigationFailure.invalidInput }
            }
            for value in [arc.meters, arc.seconds, arc.meanWh, arc.sigmaWh] {
                try validatePlanningNumber(value.value)
                if value.value == nil { incomplete = true }
            }
        }
        return incomplete
    }

    private func uniform(_ contour: EnergyContour) -> ReachBands {
        ReachBands(conservative: contour, realistic: contour, optimistic: contour)
    }

    private func empty(_ budget: P3<Double>, _ reserve: P3<Double>, reason: String? = nil) -> EnergyContour {
        let source = reason.map { DataProvenance.unavailable(reason: $0) } ?? budget.provenance
        let evidence = PlanningEvidence([source])
        return EnergyContour(polygons: evidence.value([]), spans: evidence.value([]),
                             maximumDistanceMiles: evidence.value(0), budgetWh: budget,
                             reservePercent: reserve, clipped: reason != nil)
    }
}
