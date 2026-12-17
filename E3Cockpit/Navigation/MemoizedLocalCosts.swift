import Foundation
import Synchronization

/// Scoped to one search over a single immutable cost revision.
final class MemoizedLocalCosts: LocalCosts {
    private struct Key: Hashable {
        let previous: RackTarget?
        let stop: StopNode
        let mode: RideMode

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.previous?.id == rhs.previous?.id && lhs.previous?.coordinate == rhs.previous?.coordinate
                && lhs.stop == rhs.stop && lhs.mode == rhs.mode
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(previous?.id)
            hasher.combine(stop.id)
            hasher.combine(stop.coordinate.latitude)
            hasher.combine(stop.coordinate.longitude)
            hasher.combine(stop.preferredRackID)
            hasher.combine(mode)
        }
    }

    private let source: any LocalCosts
    private let entries = Mutex<[Key: Result<AccessCost, NavigationFailure>]>([:])

    var revision: UUID { source.revision }
    var originNode: Int { source.originNode }
    var completeCoverage: Bool { source.completeCoverage }

    init(_ source: any LocalCosts) { self.source = source }

    func arcs(mode: RideMode) throws -> [PathArc] { try source.arcs(mode: mode) }

    func access(from previous: RackTarget?, to stop: StopNode, mode: RideMode) throws -> AccessCost {
        try Task.checkCancellation()
        // Access depends on the destination, rack policy and mode; dwell does not change the path.
        var destination = stop
        destination.dwellDuration = 0
        let key = Key(previous: previous, stop: destination, mode: mode)
        if let cached = entries.withLock({ $0[key] }) { return try cached.get() }
        let result: Result<AccessCost, NavigationFailure>
        do {
            result = .success(try source.access(from: previous, to: stop, mode: mode))
        } catch NavigationFailure.noRoute {
            result = .failure(.noRoute)
        } catch NavigationFailure.offline {
            result = .failure(.offline)
        }
        entries.withLock { $0[key] = result }
        return try result.get()
    }
}

extension PlanningFrame {
    func memoizingAccess() -> Self {
        Self(revision: revision, now: now, intent: intent, costs: MemoizedLocalCosts(costs),
             prechargeWh: prechargeWh)
    }
}
