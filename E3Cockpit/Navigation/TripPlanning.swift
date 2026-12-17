import Foundation
import Observation

enum ReachMode: String, CaseIterable, Sendable {
    case oneWay = "One-Way", roundTrip = "Round-Trip", reserve = "Min-Reserve"
}

struct TripMapSnapshot {
    struct Option: Identifiable {
        var id: UUID { candidate.id }
        var candidate: DetourCandidate
        var isRack: Bool
        var batterySavingsPercent: ProvenancedValue<Double>
        var durationBandMinutes: ProvenancedValue<ClosedRange<Double>>
    }

    struct Bands {
        var conservative, realistic, optimistic: ReachabilityEnvelope
        var outerFirst: [ReachabilityEnvelope] { [optimistic, realistic, conservative] }
    }

    var bands: Bands?
    var corridor: [GoogleMapBridgeView.Segment] = []
    var steepGrades: [GoogleMapBridgeView.Segment] = []
    var options: [Option] = []
}

struct PlannerResult {
    var plan: MultiStopPlan
    var feasibility: FeasibilityResult
    var maximumDwell: [UUID: ProvenancedValue<TimeInterval>]
    var returnGains: [UUID: ProvenancedValue<Double>]
}

/// The routing host publishes results here, including updated layers after a solve.
@MainActor @Observable
final class TripPlanning {
    enum Request {
        case load(TripTemplate)
        case reorder([StopNode])
        case apply(RelaxationProposal)
    }

    let host = Stage6PlanningHost()
    var maps: [ReachMode: TripMapSnapshot] = [:]
    var templates: [TripTemplate] = []
    var result: PlannerResult?
    var recalculate: ((Request) -> Void)?
    var startCycling: ((GeoCoordinate, [TripEngine.Stage]) -> String?)?
    var start: ((DetourCandidate, ReachMode) -> Bool)?

    func reorder(_ stops: [StopNode]) {
        guard let visits = result?.plan.visits, visits.count == stops.count,
              Set(visits.map(\.id)) == Set(stops.map(\.id)),
              stops.allSatisfy({ stop in visits.contains { $0.stop == stop } }) else { return }
        guard visits.indices.allSatisfy({ !FlexibleOrders.isFixed(visits[$0].stop) || stops[$0].id == visits[$0].stop.id }) else {
            return
        }
        recalculate?(.reorder(stops))
    }
}
