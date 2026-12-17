import Foundation

struct ReachEdge {
    let arc: PathArc
    let wh, meters: Double
    let evidence: PlanningEvidence
}

struct ReachLabel {
    let wh, meters: Double
    let predecessor: Int?
    let samples: Int
    let evidence: PlanningEvidence
}

enum LocalPathSearch {
    static func labels(origin: Int, edges: [ReachEdge], budget: Double,
                       transposed: Bool = false) throws -> [Int: ReachLabel] {
        let adjacency = Dictionary(grouping: edges) { transposed ? $0.arc.head : $0.arc.tail }
        var labels = [origin: ReachLabel(wh: 0, meters: 0, predecessor: nil,
                                        samples: .max, evidence: PlanningEvidence())]
        var heap = ReachHeap()
        heap.push(.init(wh: 0, node: origin))
        while let next = heap.pop() {
            try Task.checkCancellation()
            if next.wh > budget { break }
            guard let here = labels[next.node], here.wh == next.wh else { continue }
            for edge in adjacency[next.node, default: []] {
                let node = transposed ? edge.arc.tail : edge.arc.head
                let wh = here.wh + edge.wh
                guard wh <= budget, wh < (labels[node]?.wh ?? .infinity) else { continue }
                var evidence = here.evidence
                evidence.add(edge.evidence)
                labels[node] = ReachLabel(wh: wh, meters: here.meters + edge.meters, predecessor: edge.arc.id,
                                          samples: min(here.samples, edge.arc.samples), evidence: evidence)
                heap.push(.init(wh: wh, node: node))
            }
        }
        return labels
    }
}

private struct ReachHeap {
    struct Entry: Comparable {
        let wh: Double
        let node: Int

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.wh, lhs.node) < (rhs.wh, rhs.node)
        }
    }

    private var entries: [Entry] = []

    mutating func push(_ entry: Entry) {
        entries.append(entry)
        var index = entries.count - 1
        while index > 0 {
            let parent = (index - 1) / 2
            guard entries[index] < entries[parent] else { break }
            entries.swapAt(index, parent)
            index = parent
        }
    }

    mutating func pop() -> Entry? {
        guard let first = entries.first else { return nil }
        let last = entries.removeLast()
        guard !entries.isEmpty else { return first }
        entries[0] = last
        var index = 0
        while index * 2 + 1 < entries.count {
            let left = index * 2 + 1
            let right = left + 1
            let child = right < entries.count && entries[right] < entries[left] ? right : left
            guard entries[child] < entries[index] else { break }
            entries.swapAt(child, index)
            index = child
        }
        return first
    }
}
