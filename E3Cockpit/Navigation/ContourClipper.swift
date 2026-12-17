import Foundation

enum ContourClipper {
    struct Piece {
        let span: ReachedSpan
        let evidence: PlanningEvidence
    }

    private struct Witness {
        let base, slope: Double
        let samples: Int
        let evidence: PlanningEvidence

        func allowed(_ budget: Double) -> ClosedRange<Double>? {
            if slope == 0 { return base <= budget ? 0...1 : nil }
            let root = (budget - base) / slope
            let low = slope < 0 ? max(0, root) : 0
            let high = slope > 0 ? min(1, root) : 1
            return low <= high ? low...high : nil
        }
    }

    static func pieces(edge: ReachEdge, reverse: ReachEdge?, outward: ReachLabel,
                       home: [Int: ReachLabel]?, budget: Double) -> [Piece] {
        let arc = edge.arc
        var evidence = outward.evidence
        evidence.add(edge.evidence)
        let samples = min(outward.samples, arc.samples)
        let forward = outward.wh
        let along = Witness(base: forward, slope: edge.wh, samples: samples, evidence: evidence)
        guard let home else { return clip(along, nil, id: arc.id, budget: budget) }

        let through: Witness? = home[arc.head].map { label in
            var data = evidence
            data.add(label.evidence)
            return Witness(base: forward + (edge.wh + label.wh), slope: 0,
                           samples: min(samples, label.samples), evidence: data)
        }
        var turn: Witness?
        if let reverse, let label = home[arc.tail] {
            var data = evidence
            data.add(label.evidence)
            data.add(reverse.evidence)
            turn = Witness(base: forward + label.wh, slope: edge.wh + reverse.wh,
                           samples: min(samples, label.samples, reverse.arc.samples), evidence: data)
        }
        return clip(through, turn, id: arc.id, budget: budget)
    }

    private static func clip(_ first: Witness?, _ second: Witness?, id: Int, budget: Double) -> [Piece] {
        func piece(_ interval: ClosedRange<Double>, _ witness: Witness) -> Piece {
            Piece(span: ReachedSpan(arcID: id, fraction: interval, samples: witness.samples),
                  evidence: witness.evidence)
        }
        guard let first, let a = first.allowed(budget) else {
            guard let second, let b = second.allowed(budget) else { return [] }
            return [piece(b, second)]
        }
        guard let second, second.allowed(budget) != nil, second.slope > 0 else {
            if let second, let b = second.allowed(budget), second.base < first.base { return [piece(b, second)] }
            return [piece(a, first)]
        }
        // A through witness is constant and covers the whole edge.
        let crossover = min(1, max(0, (first.base - second.base) / second.slope))
        if crossover == 0 { return [piece(a, first)] }
        if crossover == 1 { return [piece(0...1, second)] }
        return [piece(0...crossover, second), piece(crossover...1, first)]
    }

    static func segments(_ points: [GeoCoordinate], in span: ClosedRange<Double>,
                         _ consume: (GeoCoordinate, GeoCoordinate, Double, Double) throws -> Void) rethrows {
        let pairs = Array(zip(points, points.dropFirst()))
        let lengths = pairs.map { $0.distance(to: $1) }
        let length = lengths.reduce(0, +)
        let start = length * span.lowerBound
        let end = length * span.upperBound
        guard start < end else { return }
        var offset = 0.0
        for ((a, b), segment) in zip(pairs, lengths) {
            let lo = max(start, offset)
            let hi = min(end, offset + segment)
            if lo < hi {
                try consume(a, b, (lo - offset) / segment, (hi - offset) / segment)
            }
            offset += segment
        }
    }
}
