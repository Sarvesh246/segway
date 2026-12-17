import Foundation

@MainActor
final class RouteGuidance {
    private weak var ride: CockpitRide?
    let location: any TripPositioning
    private var stages: [TripEngine.Stage] = []
    private var plan: MultiStopPlan?
    private var index = 0
    private var walking = false
    private var returning = false
    private var step = 0

    init(ride: CockpitRide, location: any TripPositioning) {
        self.ride = ride
        self.location = location
    }

    func start(_ plan: MultiStopPlan, stages: [TripEngine.Stage], native: Bool = false) {
        guard let ride, !ride.data.moving, !stages.isEmpty, plan.visits.count == stages.count else { return }
        if let last = plan.visits.last {
            ride.predictedTrip = TripMetrics(arrival: last.arrival, energyWh: plan.totalEnergyWh,
                                             arrivalSoCPercent: last.remainingSoCPercent)
        }
        ride.nativeRoute = native
        self.plan = plan
        self.stages = stages
        index = 0
        walking = false
        returning = false
        step = 0
        ride.navigate = { [weak self] action in
            switch action {
            case .end: self?.end()
            case .next: self?.next()
            }
        }
        publish()
        ride.guidanceID = plan.id
        location.track({ [weak self] here, date, course, accuracy in
            guard let self, let ride = self.ride else { return }
            ride.camera = .measured(.init(target: here, bearing: max(0, course)), at: date)
            if accuracy <= 25 && self.stages.indices.contains(self.index) { self.update(here, at: date) }
        }, failure: { [weak ride] in
            ride?.camera = .unavailable(reason: "GPS unavailable")
            ride?.stop?.ride.turn = .unavailable(reason: "GPS unavailable")
            ride?.stop?.walk?.turn = .unavailable(reason: "GPS unavailable")
        })
    }

    private func end() {
        location.track(nil, failure: nil)
        stages = []
        plan = nil
        ride?.stop = nil
        ride?.nativeRoute = false
        ride?.guidanceID = nil
        ride?.hasNext = false
        ride?.navigate = nil
        ride?.camera = .unavailable(reason: "Tracking stopped")
    }

    private func next() {
        guard stages.indices.contains(index + 1) else { return }
        // The rider explicitly ends the visit before being guided back to the rack.
        if walking && !returning && stages[index].back != nil {
            returning = true
        } else {
            index += 1
            walking = false
            returning = false
        }
        step = 0
        publish()
    }

    private func update(_ here: GeoCoordinate, at date: Date) {
        let stage = stages[index]
        if here.distance(to: stage.rack) <= 18 {
            if returning { next(); return }
            if !walking && stage.walk != nil {
                walking = true
                step = 0
                ride?.stop?.reachedRack = .measured(true, at: date)
            }
        }
        let path = walking ? (returning ? stage.back : stage.walk) : stage.ride
        if let path, path.steps.indices.contains(step), here.distance(to: path.steps[step].end) <= 15 {
            step += 1
        }
        publish()
    }

    private func publish() {
        guard let ride, let plan, stages.indices.contains(index) else { return }
        let stage = stages[index]
        let visit = plan.visits[index]
        let walk = returning ? stage.back : stage.walk
        let reached: ProvenancedValue<Bool> = walking
            ? (ride.stop?.reachedRack ?? .unavailable(reason: "No fix"))
            : .unavailable(reason: "Rack arrival unconfirmed")
        let eta = returning ? visit.departure.map { $0.addingTimeInterval(stage.outbound) } : visit.arrival
        ride.stop = CockpitStop(
            rack: .init(title: stage.rackName, coordinate: stage.rack, optionID: nil, isRack: stage.rackID != nil),
            destination: returning ? stage.rackName : stage.stop.title,
            ride: leg(stage.ride, walk: false), walk: walk.map { leg($0, walk: true) },
            reachedRack: reached, eta: eta, arrivalPercent: visit.remainingSoCPercent,
            finalPercent: plan.visits.last?.remainingSoCPercent ?? .unavailable(reason: "No final estimate"),
            roundTrip: stages.last?.rack == plan.origin, bufferMinutes: .unavailable(reason: "No live ETA buffer"))
        ride.hasNext = stages.indices.contains(index + 1)
    }

    private func leg(_ path: TripEngine.Path, walk: Bool) -> CockpitStop.Leg {
        let turn: ProvenancedValue<CockpitStop.Maneuver>
        if path.steps.indices.contains(step) {
            turn = TripEngine.estimate(.init(instruction: path.steps[step].instruction,
                                             symbol: walk ? "figure.walk" : "bicycle"))
        } else if step > 0 || path.miles == 0 {
            let instruction = walk && !returning ? "Next stop to return to the rack" : "End of this leg"
            turn = TripEngine.estimate(.init(instruction: instruction, symbol: "flag.checkered"))
        } else {
            turn = .unavailable(reason: "No further instructions")
        }
        return .init(turn: turn, segments: [.init(points: path.points,
            gradePercent: .unavailable(reason: "No elevation profile"))],
            distanceMiles: TripEngine.estimate(path.miles), kind: walk ? .betaWalking : .betaBicycle)
    }
}
