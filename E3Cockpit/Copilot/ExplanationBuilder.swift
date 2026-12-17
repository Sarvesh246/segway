import Foundation

enum ExplanationCategory: String, Codable, Sendable {
    case route
    case unreachable
    case rack
    case departure
}

struct RecommendationTrace: Equatable, Sendable {
    let recommendationID: String
    let category: ExplanationCategory
    let summary: String
    let segmentHistoryFactor: String?
    let whDeltaFactor: String?
    let elevationGainFactor: String?
    let rushBucketFactor: String?
    let adaptiveReserveFactor: String?
    let rackWalkFactor: String?
    let confidenceBandFactor: String?
}

@MainActor
final class ExplanationBuilder {
    private var traces: [String: RecommendationTrace] = [:]

    func record(_ trace: RecommendationTrace) {
        traces[trace.recommendationID] = trace
    }

    func explain(recommendationID: String, question: String? = nil) -> ExplainRecommendationResult? {
        guard let trace = traces[recommendationID] else { return nil }
        let q = question?.lowercased() ?? ""
        var factors: [String] = []
        if let v = trace.segmentHistoryFactor { factors.append("Segment history: \(v)") }
        if let v = trace.whDeltaFactor { factors.append("Energy delta: \(v)") }
        if let v = trace.elevationGainFactor { factors.append("Elevation gain: \(v)") }
        if let v = trace.rushBucketFactor { factors.append("Time regime: \(v)") }
        if let v = trace.adaptiveReserveFactor { factors.append("Adaptive reserve: \(v)") }
        if let v = trace.rackWalkFactor { factors.append("Rack walk/lock: \(v)") }
        if let v = trace.confidenceBandFactor { factors.append("Confidence band: \(v)") }

        let rationale: String
        if q.contains("unreachable") || trace.category == .unreachable {
            rationale = trace.adaptiveReserveFactor.map { "Unreachable under \($0). \(trace.summary)" } ?? trace.summary
        } else if q.contains("rack") || trace.category == .rack {
            rationale = trace.rackWalkFactor.map { "Selected rack based on \($0). \(trace.summary)" } ?? trace.summary
        } else if q.contains("early") || q.contains("leave") || trace.category == .departure {
            rationale = trace.rushBucketFactor.map { "Departure buffer accounts for \($0). \(trace.summary)" } ?? trace.summary
        } else {
            rationale = trace.summary
        }

        return ExplainRecommendationResult(
            recommendationID: recommendationID,
            rationale: rationale,
            factors: factors
        )
    }

    func clear() {
        traces.removeAll()
    }
}
