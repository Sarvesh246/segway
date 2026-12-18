import Foundation

struct RelaxationCandidate {
    var stops: [StopNode]
    var mode: RideMode?
    var edits: [Int: [PlanEdit]] = [:]
    var magnitudes: [Int: [Double]] = [:]
    var keys: [Int: [String]] = [:]

    mutating func add(_ edit: PlanEdit, rank: Int, magnitude: Double, key: String = "") {
        edits[rank, default: []].append(edit)
        magnitudes[rank, default: []].append(magnitude)
        keys[rank, default: []].append(key)
    }

    var magnitude: [Double] { (1...7).flatMap { magnitudes[$0, default: []].sorted() } }
    var orderedEdits: [PlanEdit] { (1...7).flatMap { edits[$0, default: []] } }
    var orderedKeys: [String] { (1...7).flatMap { keys[$0, default: []] } }
}

struct RelaxationSequence {
    private let frame: PlanningFrame
    private let limits: [Int]
    private let modes: [RideMode]

    init(_ frame: PlanningFrame) {
        self.frame = frame
        switch frame.intent.energy.mode.value {
        case .sport: modes = [.drive, .eco]
        case .drive: modes = [.eco]
        case .eco, nil: modes = []
        }
        let flexible = frame.intent.stops.filter { !FlexibleOrders.isFixed($0) }
        let trims = flexible.filter {
            guard let minimum = frame.intent.rules[$0.id]?.minimumDwell.value else { return true }
            return $0.dwellDuration - minimum >= 1
        }
        let swaps = flexible.filter { frame.intent.rules[$0.id]?.substitutes.isEmpty == false }
        let drops = flexible.filter { frame.intent.rules[$0.id]?.optionalPriority != nil }
        let hasDeadline = frame.intent.rules.values.contains { $0.deadline != nil }
        let canLeaveEarlier = hasDeadline && (frame.intent.requestedStart.value?.timeIntervalSince(frame.now) ?? 0) >= 1
        limits = [0, canLeaveEarlier ? 1 : 0, modes.isEmpty ? 0 : 1, flexible.count > 1 ? 1 : 0,
                  trims.count, swaps.count, frame.intent.supply == nil ? 0 : 1,
                  min(drops.count, max(0, frame.intent.stops.count - 1))]
    }

    var maximumCount: Int { limits.reduce(0, +) }

    func ranks<T>(count: Int, visit: ([Int]) async throws -> T?) async throws -> T? {
        func build(_ ranks: [Int], first: Int, used: Int) async throws -> T? {
            try Task.checkCancellation()
            if ranks.count == count { return try await visit(ranks) }
            for rank in first...7 {
                guard rank == first ? used < limits[rank] : limits[rank] > 0 else { continue }
                let nextUsed = rank == first ? used + 1 : 1
                let capacity = limits[rank...].reduce(0, +) - nextUsed
                guard capacity >= count - ranks.count - 1 else { continue }
                if let result = try await build(ranks + [rank], first: rank, used: nextUsed) { return result }
            }
            return nil
        }
        return try await build([], first: 1, used: 0)
    }

    func candidates(ranks: [Int], canImprove: ([Double]) -> Bool,
                    visit: (RelaxationCandidate) async throws -> Void) async throws {
        var candidate = RelaxationCandidate(stops: frame.intent.stops)
        for _ in ranks.filter({ $0 == 7 }) {
            try Task.checkCancellation()
            let eligible = candidate.stops.compactMap { stop -> (Int, String, UUID)? in
                guard !FlexibleOrders.isFixed(stop), let priority = frame.intent.rules[stop.id]?.optionalPriority
                else { return nil }
                return (priority, stop.id.uuidString, stop.id)
            }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
            guard candidate.stops.count > 1, let (priority, key, id) = eligible.first else { return }
            candidate.stops.removeAll { $0.id == id }
            candidate.add(.drop(id), rank: 7, magnitude: Double(priority), key: key)
        }
        let explicit = [5, 4, 2].flatMap { rank in ranks.filter { $0 == rank } }

        func lowerBound(_ candidate: RelaxationCandidate) -> [Double] {
            var values: [Double] = []
            for rank in 1...7 {
                let count = ranks.filter { $0 == rank }.count
                if count == 0 { continue }
                var available = candidate.magnitudes[rank, default: []]
                if rank == 4, available.count < count {
                    available += Array(repeating: 1, count: count - available.count)
                }
                guard count == available.count else { break }
                values += available.sorted()
            }
            return values
        }

        func yield(_ candidate: RelaxationCandidate, at index: Int, after lastID: String = "") async throws {
            try Task.checkCancellation()
            guard canImprove(lowerBound(candidate)) else { return }
            guard index < explicit.count else { try await visit(candidate); return }
            let rank = explicit[index]
            if index > 0, explicit[index - 1] != rank, !lastID.isEmpty {
                try await yield(candidate, at: index)
                return
            }
            if rank == 2 {
                for (position, mode) in modes.enumerated() {
                    var next = candidate
                    next.mode = mode
                    next.add(.mode(mode), rank: 2, magnitude: Double(position), key: mode.rawValue)
                    try await yield(next, at: index + 1)
                }
                return
            }
            let flexible = candidate.stops.indices.filter { !FlexibleOrders.isFixed(candidate.stops[$0]) }
            for position in flexible.sorted(by: { candidate.stops[$0].id.uuidString < candidate.stops[$1].id.uuidString }) {
                let stop = candidate.stops[position]
                let key = stop.id.uuidString
                guard key > lastID, let rule = frame.intent.rules[stop.id] else { continue }
                if rank == 5 {
                    for substitute in rule.substitutes {
                        try Task.checkCancellation()
                        var replacement = stop
                        replacement.title = substitute.title
                        replacement.coordinate = substitute.coordinate
                        replacement.placeID = substitute.placeID
                        replacement.preferredRackID = substitute.preferredRackID
                        guard replacement != stop else { continue }
                        var next = candidate
                        next.stops[position] = replacement
                        next.edits[5, default: []].append(.venue(stop.id, replacement))
                        next.keys[5, default: []].append(key + "|" + substitute.id.uuidString)
                        try await yield(next, at: index + 1, after: key)
                    }
                } else if let minimum = rule.minimumDwell.value, rule.minimumDwell.hasFreshPlanningValue {
                    let maximum = floor(stop.dwellDuration - minimum)
                    // About 120 trials per stop; second-by-second trimming exhausted the trial limit.
                    let increment = max(1, floor(maximum / 120))
                    var cut = min(increment, maximum)
                    while cut <= maximum {
                        try Task.checkCancellation()
                        var next = candidate
                        next.stops[position].dwellDuration -= cut
                        let dwell = PlanningEvidence([rule.minimumDwell.provenance])
                            .value(next.stops[position].dwellDuration)
                        next.add(.dwell(stop.id, dwell), rank: 4, magnitude: cut, key: key)
                        guard canImprove(lowerBound(next)) else { break }
                        if next.stops[position].dwellDuration < stop.dwellDuration {
                            try await yield(next, at: index + 1, after: key)
                        }
                        guard cut < maximum else { break }
                        cut = min(maximum, cut + increment)
                    }
                } else if stop.dwellDuration >= 1 {
                    throw PlanningSearchError.incomplete
                }
            }
        }

        guard ranks.contains(3) else { try await yield(candidate, at: 0); return }
        try await FlexibleOrders(candidate.stops).byInversions(canImprove: { inversions in
            var bounded = candidate
            bounded.magnitudes[3] = [Double(inversions)]
            return canImprove(lowerBound(bounded))
        }) { order, inversions in
            let ids = order.map(\.id)
            var reordered = candidate
            reordered.stops = order
            reordered.add(.order(ids), rank: 3, magnitude: Double(inversions),
                          key: ids.map(\.uuidString).joined(separator: "|"))
            try await yield(reordered, at: 0)
        }
    }
}
