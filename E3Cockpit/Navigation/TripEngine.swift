import Foundation

/// One immutable route snapshot drives both the proposal and the cockpit.
enum TripEngine {
    struct Path: Sendable {
        struct Step: Sendable {
            let instruction: String
            let end: GeoCoordinate
        }
        let points: [GeoCoordinate]
        let steps: [Step]
        let seconds: TimeInterval
        let miles: Double
    }

    struct Stage: Sendable {
        let stop: StopNode
        let rackID: String?
        let rackName: String
        let rack: GeoCoordinate
        let ride: Path
        let walk: Path?
        let back: Path?
        /// A class occupies the entire scheduled interval even when arriving early.
        var endsAt: Date?
        var inbound: TimeInterval { ride.seconds + (walk?.seconds ?? 0) }
        var outbound: TimeInterval { back?.seconds ?? 0 }
    }

    struct Battery: Sendable {
        let charge: ProvenancedValue<Double>
        let mode: ProvenancedValue<RideMode>
        let capacity: ProvenancedValue<Double>
        let rates: EnergyBaselines
        let reserve: ProvenancedValue<Double>
        /// Weather and terrain relative to the flat baseline; 1 when unknown.
        var conditions: Double = 1

        var rate: ProvenancedValue<Double> {
            guard let mode = mode.value else { return .unavailable(reason: "Ride mode unknown") }
            return rates[mode]
        }

        var source: DataProvenance {
            let inputs = [charge.provenance, mode.provenance, capacity.provenance, rate.provenance, reserve.provenance]
            let dates = inputs.compactMap { value -> Date? in
                if case .stale(let date) = value { return date }
                return nil
            }
            if let oldest = dates.min() { return .stale(lastMeasured: oldest) }
            return charge.provenance
        }

        private func prediction(_ number: Double) -> ProvenancedValue<Double> {
            if case .stale(let date) = source { return .stale(number, lastMeasured: date) }
            if case .estimated(let confidence, let samples) = rate.provenance {
                return .estimated(number, confidence: confidence, sampleCount: samples)
            }
            return estimate(number)
        }

        func energy(_ miles: Double) -> ProvenancedValue<Double> {
            guard let rate = rate.value, rate.isFinite, rate > 0 else {
                return .unavailable(reason: "No energy baseline")
            }
            return prediction(miles * rate * conditions)
        }

        func remaining(_ miles: Double) -> ProvenancedValue<Double> {
            guard let start = charge.value, (0...100).contains(start),
                  let wh = capacity.value, wh.isFinite, wh > 0, let used = energy(miles).value else {
                return .unavailable(reason: "Charge, mode or usable capacity missing")
            }
            return prediction(max(0, start - used / wh * 100))
        }
    }

    struct Solution: Sendable {
        let card: ProposedItineraryCard
        let latest: ProvenancedValue<Date>
    }

    // A routing estimate has no empirical confidence until compared with recorded rides.
    static func estimate<T: Sendable>(_ value: T) -> ProvenancedValue<T> {
        .estimated(value, confidence: 0, sampleCount: 0)
    }

    static func solve(title: String, origin: GeoCoordinate, stages: [Stage],
                      battery: Battery, now: Date, startNow: Bool = false) -> Solution {
        var latest: Date?
        for stage in stages.reversed() {
            var limit = latest?.addingTimeInterval(-stage.outbound - stage.stop.dwellDuration)
            if case .fixedDeadline(let deadline) = stage.stop.timing {
                limit = min(limit ?? deadline, deadline)
            }
            latest = limit?.addingTimeInterval(-stage.inbound)
        }
        let departure = startNow ? now : max(now, latest?.addingTimeInterval(-300) ?? now)
        var cursor = departure
        var miles = 0.0
        var constraints: [FeasibilityResult.Constraint] = []
        var visits: [MultiStopPlan.Visit] = []
        for stage in stages {
            let arrival = cursor.addingTimeInterval(stage.inbound)
            if case .fixedDeadline(let deadline) = stage.stop.timing, arrival > deadline {
                constraints.append(.deadline(stopID: stage.stop.id))
            }
            let leave = stage.endsAt.map { max($0, arrival) } ?? arrival.addingTimeInterval(stage.stop.dwellDuration)
            miles += stage.ride.miles
            visits.append(.init(stop: stage.stop, arrival: estimate(arrival), departure: estimate(leave),
                                remainingSoCPercent: battery.remaining(miles), rackID: stage.rackID))
            cursor = leave.addingTimeInterval(stage.outbound)
        }
        let remaining = battery.remaining(miles)
        var status = FeasibilityResult.Status.undetermined
        if let value = remaining.value, let floor = battery.reserve.value, (0...100).contains(floor) {
            if value <= 0 || value < floor { constraints.append(.reserve) }
            else if !battery.source.isStale { status = .feasible }
        } else if remaining.value == 0 {
            constraints.append(.reserve)
        }
        if !constraints.isEmpty { status = .infeasible }
        let plan = MultiStopPlan(origin: origin, visits: visits, departure: estimate(departure),
                                 totalEnergyWh: battery.energy(miles))
        let result = FeasibilityResult(status: status, affectedConstraints: constraints, minimumSoCPercent: remaining)
        return Solution(card: .init(title: title, plan: plan, feasibility: result),
                        latest: latest.map { estimate($0) } ?? .unavailable(reason: "No fixed deadline"))
    }

    /// Nearest first within each due day. Never move a later day's task ahead of an earlier day.
    static func ordered(_ stops: [StopNode], from origin: GeoCoordinate, calendar: Calendar = .current) -> [StopNode] {
        var pending = stops
        var position = origin
        var result: [StopNode] = []
        func day(_ stop: StopNode) -> Date {
            if case .fixedDeadline(let date) = stop.timing { return calendar.startOfDay(for: date) }
            return .distantFuture
        }
        while let index = pending.indices.min(by: {
            (day(pending[$0]), position.distance(to: pending[$0].coordinate)) <
            (day(pending[$1]), position.distance(to: pending[$1].coordinate))
        }) {
            let next = pending.remove(at: index)
            position = next.coordinate
            result.append(next)
        }
        return result
    }
}
