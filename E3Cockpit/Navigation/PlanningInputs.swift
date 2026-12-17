import Foundation

struct VisitRule: Sendable {
    let deadline, occupiedUntil: P3<Date>?
    let prep, lock, minimumDwell: P3<TimeInterval>
    let optionalPriority: Int?
    let substitutes: [StopNode]
}

struct ChargeSupply: Sendable {
    let availableFrom, availableUntil: P3<Date>
    /// Confirmed sustained net battery power over the proposed interval.
    let netWatts, ceilingPercent: P3<Double>
}

struct TripIntent: Sendable {
    let id: UUID
    let origin: P3<GeoCoordinate>
    let earliestStart, requestedStart: P3<Date>
    let stops: [StopNode]
    let rules: [UUID: VisitRule]
    let energy: EnergyInputs
    let supply: ChargeSupply?
}

struct PlanningFrame: Sendable {
    let revision: UUID
    let now: Date
    let intent: TripIntent
    let costs: any LocalCosts
    var prechargeWh: P3<Double>? = nil

    func replacing(stops: [StopNode]? = nil, start: P3<Date>? = nil,
                   mode: P3<RideMode>? = nil, credit: P3<Double>? = nil) -> Self {
        let stops = stops ?? intent.stops
        let ids = Set(stops.map(\.id))
        let e = intent.energy
        let energy = EnergyInputs(mode: mode ?? e.mode, recovery: e.recovery, massKg: e.massKg,
                                  usableWh: e.usableWh, chargePercent: e.chargePercent,
                                  reservePercent: e.reservePercent, rates: e.rates)
        let updated = TripIntent(id: intent.id, origin: intent.origin, earliestStart: intent.earliestStart,
                                 requestedStart: start ?? intent.requestedStart, stops: stops,
                                 rules: intent.rules.filter { ids.contains($0.key) }, energy: energy,
                                 supply: intent.supply)
        return Self(revision: revision, now: now, intent: updated, costs: costs, prechargeWh: credit ?? prechargeWh)
    }
}

enum PlanningSearchError: Error { case incomplete }
