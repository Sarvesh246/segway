import Foundation

struct FlexibleOrders {
    private let stops: [StopNode]
    private let blocks: [Range<Int>]

    init(_ stops: [StopNode]) {
        self.stops = stops
        var ranges: [Range<Int>] = []
        var first = 0
        for index in stops.indices where Self.isFixed(stops[index]) {
            if first < index { ranges.append(first..<index) }
            first = index + 1
        }
        if first < stops.count { ranges.append(first..<stops.count) }
        blocks = ranges
    }

    static func isFixed(_ stop: StopNode) -> Bool {
        if case .fixedDeadline = stop.timing { return true }
        return false
    }

    func allows(_ order: [StopNode]) -> Bool {
        guard order.count == stops.count else { return false }
        for index in stops.indices where Self.isFixed(stops[index]) {
            if order[index].id != stops[index].id { return false }
        }
        return blocks.allSatisfy { Set(stops[$0].map(\.id)) == Set(order[$0].map(\.id)) }
    }

    func enumerate(limit: Int, _ visit: ([StopNode]) async throws -> Void) async throws {
        var iterator = makeIterator()
        var count = 0
        while let order = iterator.next() {
            try Task.checkCancellation()
            guard count < limit else { throw PlanningSearchError.incomplete }
            count += 1
            try await visit(order)
        }
    }

    func makeIterator() -> Iterator { Iterator(stops: stops, blocks: blocks) }

    /// Stream increasing inversion counts without materializing permutations. Taking the item at
    /// position j adds j inversions against the remaining items in that block.
    func byInversions(canImprove: (Int) -> Bool,
                      _ visit: ([StopNode], Int) async throws -> Void) async throws {
        let sizes = blocks.map { $0.count }
        let suffixMax = sizes.indices.map { index in
            sizes.dropFirst(index + 1).reduce(0) { $0 + Self.maximumInversions($1) }
        }
        let maximum = sizes.reduce(0) { $0 + Self.maximumInversions($1) }
        guard maximum > 0 else { return }

        func fill(_ order: [StopNode], block: Int, pending: [StopNode], remaining: Int,
                  target: Int) async throws {
            try Task.checkCancellation()
            if block == blocks.count {
                if remaining == 0 { try await visit(order, target) }
                return
            }
            if pending.isEmpty {
                let next = block + 1
                let nextStops = next < blocks.count ? Array(stops[blocks[next]]) : []
                try await fill(order, block: next, pending: nextStops, remaining: remaining, target: target)
                return
            }
            let slot = blocks[block].upperBound - pending.count
            let choices = pending.indices.sorted { pending[$0].id.uuidString < pending[$1].id.uuidString }
            let upper = Self.maximumInversions(pending.count - 1) + suffixMax[block]
            for index in choices where index <= remaining && remaining - index <= upper {
                var nextOrder = order
                var nextPending = pending
                nextOrder[slot] = nextPending.remove(at: index)
                try await fill(nextOrder, block: block, pending: nextPending,
                               remaining: remaining - index, target: target)
            }
        }

        for inversions in 1...maximum {
            try Task.checkCancellation()
            guard canImprove(inversions) else { break }
            try await fill(stops, block: 0, pending: Array(stops[blocks[0]]),
                           remaining: inversions, target: inversions)
        }
    }

    private static func maximumInversions(_ count: Int) -> Int {
        count * max(0, count - 1) / 2
    }

    struct Iterator: IteratorProtocol {
        private let blocks: [Range<Int>]
        private var current: [StopNode]?

        init(stops: [StopNode], blocks: [Range<Int>]) {
            self.blocks = blocks
            var ordered = stops
            for block in blocks {
                ordered.replaceSubrange(block, with: ordered[block].sorted(by: Self.less))
            }
            current = ordered
        }

        mutating func next() -> [StopNode]? {
            guard var order = current else { return nil }
            let result = order
            for block in blocks.reversed() {
                if let pivot = block.dropLast().last(where: { Self.less(order[$0], order[$0 + 1]) }),
                   let successor = block.last(where: { Self.less(order[pivot], order[$0]) }) {
                    order.swapAt(pivot, successor)
                    let suffix = (pivot + 1)..<block.upperBound
                    order.replaceSubrange(suffix, with: Array(order[suffix].reversed()))
                    current = order
                    return result
                }
                order.replaceSubrange(block, with: Array(order[block].reversed()))
            }
            current = nil
            return result
        }

        private static func less(_ a: StopNode, _ b: StopNode) -> Bool {
            a.id.uuidString < b.id.uuidString
        }
    }
}
