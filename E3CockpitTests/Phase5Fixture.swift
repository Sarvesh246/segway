import Foundation
@testable import E3Cockpit

struct Phase5Fixture: LocalCosts {
    let revision = UUID()
    var originNode = 0
    var completeCoverage = true
    var graph: [PathArc] = []
    var path: @Sendable (RackTarget?, StopNode, RideMode) throws -> AccessCost = { _, stop, _ in
        Phase5Fixture.access(stop)
    }

    func arcs(mode: RideMode) throws -> [PathArc] { graph }

    func access(from previous: RackTarget?, to stop: StopNode, mode: RideMode) throws -> AccessCost {
        try path(previous, stop, mode)
    }

    static let origin = GeoCoordinate(latitude: 30.612, longitude: -96.342)
    static let now = Date(timeIntervalSinceReferenceDate: 900_000_000)

    static func estimate<T: Sendable>(_ value: T, samples: Int = 8) -> P3<T> {
        .estimated(value, confidence: 0.8, sampleCount: samples)
    }

    static func frame(_ stops: [StopNode] = [], rules: [UUID: VisitRule] = [:],
                      costs: Self = Self(), delay: Double = 0, capacity: Double = 100,
                      charge: Double = 50, reserve: Double = 10, mode: RideMode = .drive,
                      supply: ChargeSupply? = nil) -> PlanningFrame {
        let energy = EnergyInputs(mode: estimate(mode), recovery: estimate(.medium), massKg: estimate(90),
                                  usableWh: estimate(capacity), chargePercent: .measured(charge, at: now),
                                  reservePercent: estimate(reserve), rates: EnergyBaselines())
        let intent = TripIntent(id: UUID(), origin: estimate(origin), earliestStart: estimate(now),
                                requestedStart: estimate(now.addingTimeInterval(delay)), stops: stops,
                                rules: rules, energy: energy, supply: supply)
        return PlanningFrame(revision: UUID(), now: now, intent: intent, costs: costs)
    }

    static func rule(_ stop: StopNode, prep: Double = 0, lock: Double = 0, occupied: Double? = nil,
                     minimum: Double? = nil, priority: Int? = nil, substitutes: [StopNode] = []) -> VisitRule {
        let deadline: P3<Date>?
        if case .fixedDeadline(let due) = stop.timing { deadline = estimate(due) } else { deadline = nil }
        return VisitRule(deadline: deadline, occupiedUntil: occupied.map { estimate(now.addingTimeInterval($0)) },
                         prep: estimate(prep), lock: estimate(lock), minimumDwell: estimate(minimum ?? stop.dwellDuration),
                         optionalPriority: priority, substitutes: substitutes)
    }

    static func stop(_ title: String, due: Double? = nil, dwell: Double = 0) -> StopNode {
        StopNode(title: title, coordinate: origin,
                 timing: due.map { .fixedDeadline(now.addingTimeInterval($0)) } ?? .flexibleErrand,
                 dwellDuration: dwell)
    }

    static func access(_ stop: StopNode, ride: Double = 60, walk: Double = 0, back: Double = 0,
                       wh: Double = 5, meters: Double = 100) -> AccessCost {
        AccessCost(rack: RackTarget(id: stop.id.uuidString, coordinate: stop.coordinate),
                   rideMeters: estimate(meters), rideSeconds: estimate(ride), walkIn: estimate(walk),
                   walkBack: estimate(back), wh: estimate(wh), arcIDs: [])
    }

    static func arc(_ id: Int, _ tail: Int, _ head: Int, _ points: [GeoCoordinate],
                    wh: Double, sigma: Double = 0, reverse: Int? = nil, samples: Int = 5) -> PathArc {
        PathArc(id: id, tail: tail, head: head, reverseID: reverse, points: points,
                meters: estimate(zip(points, points.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }),
                seconds: estimate(60), meanWh: estimate(wh), sigmaWh: estimate(sigma), samples: samples)
    }
}
