#if DEBUG
import Foundation

/// Illustrative campus fixtures only. Never used to predict a real ride.
@MainActor
enum CampusPlanningPreview {
    private static let origin = GeoCoordinate(latitude: 30.6152, longitude: -96.3429)
    private static let zach = GeoCoordinate(latitude: 30.6207, longitude: -96.3385)
    private static let msc = GeoCoordinate(latitude: 30.6122, longitude: -96.3414)
    private static let rec = GeoCoordinate(latitude: 30.6078, longitude: -96.3459)
    private static let morning = Calendar.current.date(from: DateComponents(
        year: 2026, month: 9, day: 14, hour: 8, minute: 30
    )) ?? .now

    private static func estimate<T: Sendable>(_ value: T) -> ProvenancedValue<T> {
        .estimated(value, confidence: 0.82, sampleCount: 0)
    }

    static func makeRide() -> CockpitRide {
        let ride = CockpitRide()
        let session = ride.planning
        let lab = StopNode(title: "ZACH · ENGR 216", coordinate: zach,
                           timing: .fixedDeadline(morning.addingTimeInterval(1_800)), dwellDuration: 3_000)
        let coffee = StopNode(title: "MSC · Coffee", coordinate: msc, dwellDuration: 480)
        let gym = StopNode(title: "Student Rec Center", coordinate: rec, dwellDuration: 2_700)
        let grocery = StopNode(title: "H-E-B · Texas Ave",
                               coordinate: .init(latitude: 30.6104, longitude: -96.3162), dwellDuration: 900)
        session.templates = [
            TripTemplate(name: "Monday Classes", stops: [coffee, lab, gym]),
            TripTemplate(name: "Grocery Run", stops: [grocery, coffee]),
            TripTemplate(name: "Rec Commute", stops: [gym, coffee])
        ]
        var stops = [coffee, lab, gym]
        var drive = false
        session.result = solve(stops, drive: drive)
        session.recalculate = { [weak session] request in
            switch request {
            case .load(let template):
                stops = template.stops
                drive = template.preferredRideMode == .drive
            case .reorder(let updated): stops = updated
            case .apply(let fix):
                switch fix.change {
                case .changeRideMode(.drive): drive = true
                case .removeFlexibleStop(let id): stops.removeAll { $0.id == id }
                default: return
                }
            }
            session?.result = solve(stops, drive: drive)
        }
        for mode in ReachMode.allCases {
            let scale: Double = switch mode {
            case .oneWay: 1.5
            case .roundTrip: 1
            case .reserve: 0.85
            }
            session.maps[mode] = TripMapSnapshot(
                bands: .init(conservative: envelope(scale * 0.78), realistic: envelope(scale),
                             optimistic: envelope(scale * 1.2, confidence: 0.48)),
                corridor: [.init(points: [msc, origin, zach], gradePercent: estimate(2))],
                steepGrades: [.init(points: [rec, msc], gradePercent: estimate(13))],
                options: [option("Zachry Engineering", zach), option("MSC · Bike racks", msc, rack: true)]
            )
        }
        session.start = { [weak session] candidate, _ in
            stops = candidate.proposedPlan.visits.map(\.stop)
            drive = true
            session?.result = solve(stops, drive: drive)
            return true
        }
        ride.send = { _ in }
        return ride
    }

    private static func solve(_ stops: [StopNode], drive: Bool) -> PlannerResult {
        var time = morning
        var previous = origin
        var charge = 42.0
        var visits: [MultiStopPlan.Visit] = []
        var dwell: [UUID: ProvenancedValue<TimeInterval>] = [:]
        var constraints: [FeasibilityResult.Constraint] = []
        var fixes: [RelaxationProposal] = []
        var gains: [UUID: ProvenancedValue<Double>] = [:]
        for stop in stops {
            let distance = previous.distance(to: stop.coordinate)
            time.addTimeInterval(120 + distance / (drive ? 4 : 5))
            charge -= (drive ? 4 : 7) + distance / 500
            let arrival = time
            if case .fixedDeadline(let deadline) = stop.timing {
                if time > deadline {
                    constraints.append(.deadline(stopID: stop.id))
                    if let first = visits.first, case .flexibleErrand = first.stop.timing {
                        fixes.append(.init(change: .removeFlexibleStop(stopID: first.id),
                                           reason: "Skip \(first.stop.title) to reach lab on time"))
                    }
                }
                if let last = visits.last {
                    dwell[last.id] = estimate(max(0, last.stop.dwellDuration + deadline.timeIntervalSince(time)))
                }
                time = max(time, deadline)
            }
            time.addTimeInterval(stop.dwellDuration)
            dwell[stop.id] = estimate(max(stop.dwellDuration, 3_600))
            visits.append(.init(stop: stop, arrival: estimate(arrival), departure: estimate(time),
                                remainingSoCPercent: estimate(charge.rounded())))
            previous = stop.coordinate
        }
        let plan = MultiStopPlan(origin: origin, visits: visits, departure: estimate(morning),
                                 totalEnergyWh: estimate((42 - charge) * 3.6))
        let returned = charge - previous.distance(to: origin) / 400
        if returned < 16 {
            constraints.append(.reserve)
            if !drive {
                let fix = RelaxationProposal(change: .changeRideMode(.drive), reason: "Switch to Drive")
                fixes.append(fix)
                gains[fix.id] = estimate(Double(stops.count * 3))
            }
        }
        let result = FeasibilityResult(status: constraints.isEmpty ? .feasible : .infeasible,
                                       affectedConstraints: constraints, minimumSoCPercent: estimate(returned),
                                       relaxationProposals: fixes)
        return PlannerResult(plan: plan, feasibility: result, maximumDwell: dwell, returnGains: gains)
    }

    private static func option(_ name: String, _ point: GeoCoordinate, rack: Bool = false) -> TripMapSnapshot.Option {
        let stop = StopNode(title: name, coordinate: point)
        let result = solve([stop], drive: true)
        let trip = DetourCandidate(stop: stop, proposedPlan: result.plan,
                                   addedDuration: estimate(rack ? 90 : 120),
                                   addedEnergyWh: estimate(rack ? -21.6 : 7.2), feasibility: result.feasibility)
        return .init(candidate: trip, isRack: rack, batterySavingsPercent: estimate(rack ? 6 : -2),
                     durationBandMinutes: estimate(rack ? 3...5 : 4...7))
    }

    private static func envelope(_ scale: Double, confidence: Double = 0.82) -> ReachabilityEnvelope {
        let points = (0..<48).map { index -> GeoCoordinate in
            let angle = Double(index) * .pi / 24
            let radius = scale * (1 + 0.07 * sin(5 * angle))
            return .init(latitude: origin.latitude + 0.009 * radius * sin(angle),
                         longitude: origin.longitude + 0.010 * radius * cos(angle))
        }
        return .init(origin: origin, boundary: .estimated(points, confidence: confidence, sampleCount: 0),
                     maximumDistanceMiles: estimate(scale * 0.66), energyBudgetWh: estimate(30),
                     reserveSoCPercent: estimate(16))
    }
}
#endif
