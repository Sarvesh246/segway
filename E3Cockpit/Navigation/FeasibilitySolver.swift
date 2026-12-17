import Foundation

struct ChargeWindowProposal: Sendable {
    let start, end: P3<Date>
    let addedWh, targetPercent: P3<Double>
}

enum PlanEdit: Sendable {
    case leaveEarlier(P3<Date>)
    case mode(RideMode)
    case order([UUID])
    case dwell(UUID, P3<TimeInterval>)
    case venue(UUID, StopNode)
    case precharge(ChargeWindowProposal)
    case drop(UUID)
}

struct PlanFix: Sendable {
    let baseRevision: UUID
    let edits: [PlanEdit]
    let verified: PlanEvaluation
    var elapsedDeltaSeconds: P3<TimeInterval> = .unavailable(reason: "Baseline elapsed time unavailable")
    var energyDeltaWh: P3<Double> = .unavailable(reason: "Baseline energy unavailable")
}

enum SolveOutcome: Sendable {
    case alreadyFeasible(PlanEvaluation)
    case suggestion(PlanFix)
    case exhausted(PlanEvaluation)
    case undetermined(String)
}

protocol FeasibilitySolving: Sendable {
    func solve(_ frame: PlanningFrame) async throws -> SolveOutcome
}

struct FeasibilitySolver: FeasibilitySolving {
    private let planner: any MultiStopPlanning
    private let trialLimit: Int

    init(planner: any MultiStopPlanning = MultiStopPlanner(), trialLimit: Int = 100_000) {
        self.planner = planner
        self.trialLimit = min(100_000, max(1, trialLimit))
    }

    func solve(_ input: PlanningFrame) async throws -> SolveOutcome {
        try Task.checkCancellation()
        let frame = input.memoizingAccess()
        let trials = RelaxationTrials(planner: planner, limit: trialLimit)
        do {
            let baseline = try await trials.evaluate(frame)
            switch baseline.feasibility.status {
            case .feasible: return .alreadyFeasible(baseline)
            case .undetermined: return .undetermined("Baseline requires fresh local planning evidence")
            case .infeasible: break
            }
            guard frame.costs.completeCoverage else { return .undetermined("Local graph coverage is incomplete") }
            let sequence = RelaxationSequence(frame)
            guard sequence.maximumCount > 0 else { return .exhausted(baseline) }
            for count in 1...sequence.maximumCount {
                let fix = try await sequence.ranks(count: count) { ranks -> PlanFix? in
                    var best: RankedFix?
                    var unresolved: [Double]?
                    func recordUnknown(_ magnitude: [Double]) {
                        if unresolved.map({ magnitude.lexicographicallyPrecedes($0) }) ?? true {
                            unresolved = magnitude
                        }
                    }
                    func canImprove(_ lowerBound: [Double]) -> Bool {
                        guard let best else { return true }
                        return !best.magnitude.lexicographicallyPrecedes(lowerBound)
                    }
                    try await sequence.candidates(ranks: ranks, canImprove: canImprove) { candidate in
                        try Task.checkCancellation()
                        switch try await trials.verify(candidate, ranks: ranks, baseline: baseline, original: frame) {
                        case .rejected: break
                        case .unknown(let magnitude): recordUnknown(magnitude)
                        case .verified(let fix):
                            if best.map({ fix < $0 }) ?? true { best = fix }
                        }
                    }
                    if let unresolved, canImprove(unresolved) {
                        throw PlanningSearchError.incomplete
                    }
                    return best?.fix
                }
                if let fix { return .suggestion(fix) }
            }
            return .exhausted(baseline)
        } catch PlanningSearchError.incomplete {
            return .undetermined("Search could not verify the minimum within the available evidence and trial limit")
        }
    }
}

struct RankedFix: Comparable {
    let fix: PlanFix
    let magnitude: [Double]
    let metrics: PlanMetrics
    let keys: [String]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.magnitude == rhs.magnitude && lhs.metrics == rhs.metrics && lhs.keys == rhs.keys
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.magnitude != rhs.magnitude { return lhs.magnitude.lexicographicallyPrecedes(rhs.magnitude) }
        if lhs.metrics != rhs.metrics { return lhs.metrics < rhs.metrics }
        return lhs.keys.lexicographicallyPrecedes(rhs.keys)
    }
}

enum TrialResult {
    case rejected
    case unknown([Double])
    case verified(RankedFix)
}
