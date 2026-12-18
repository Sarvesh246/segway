import Foundation

@MainActor
final class RouteGuidance {
    private weak var ride: CockpitRide?
    let location: any TripPositioning
    var replanHandler: ((GeoCoordinate, TripEngine.Stage) async -> TripEngine.Stage?)?
    private var stages: [TripEngine.Stage] = []
    private var plan: MultiStopPlan?
    private var index = 0
    private var walking = false
    private var returning = false
    private var step = 0
    private var progress: TripEngine.Path.Progress?
    private var lastFix: GeoCoordinate?
    private var offRouteCount = 0
    private var lastReplanAt: Date?
    private var replanTask: Task<Void, Never>?

    init(ride: CockpitRide, location: any TripPositioning) {
        self.ride = ride
        self.location = location
    }

    func start(_ plan: MultiStopPlan, stages: [TripEngine.Stage], native: Bool = false,
               usableCapacityWh: Double = EnergyPredictor.priorCapacityWh,
               capacityProvenance: DataProvenance = .estimated(confidence: 0, sampleCount: 0)) {
        guard let ride, !ride.data.moving, !stages.isEmpty, plan.visits.count == stages.count else { return }
        if let last = plan.visits.last {
            ride.predictedTrip = TripMetrics(arrival: last.arrival, energyWh: plan.totalEnergyWh,
                                             arrivalSoCPercent: last.remainingSoCPercent)
        }
        let totalMeters = stages.reduce(0.0) { $0 + $1.ride.miles * EnergyPredictor.metersPerMile }
        let totalWh = plan.totalEnergyWh.value
        var cumulative = 0.0
        let profile: [(endMeters: Double, wh: Double)] = stages.compactMap { stage in
            let segM = stage.ride.miles * EnergyPredictor.metersPerMile
            cumulative += segM
            guard let totalWh, totalMeters > 0 else { return nil }
            return (endMeters: cumulative, wh: totalWh * (segM / totalMeters))
        }
        let returnWh = (stages.last?.stop.title == "Return to start" ? profile.last?.wh : nil)
        ride.routeEnergyProfile = .init(plannedRouteWh: totalWh, segmentProfile: profile, returnLegWh: returnWh,
                                        usableCapacityWh: usableCapacityWh, capacityProvenance: capacityProvenance)
        ride.nativeRoute = native
        self.plan = plan
        self.stages = stages
        index = 0; walking = false; returning = false; step = 0
        progress = nil; lastFix = nil; offRouteCount = 0; lastReplanAt = nil; replanTask?.cancel()
        ride.navigate = { [weak self] action in
            switch action { case .end: self?.end(); case .next: self?.next() }
        }
        ride.onValidatedFix = { [weak self] here, date, accuracy in
            self?.update(here, at: date, accuracy: accuracy)
        }
        publish()
        ride.guidanceID = plan.id
        ride.cameraController.recenter()
        let firstInstruction = stages.first?.ride.steps.first?.instruction
        ride.speechCoordinator.startRoute(routeID: plan.id, destination: stages.first?.stop.title ?? "destination", firstInstruction: firstInstruction)
        if ride.liveTracker?.isTracking != true {
            let tracker = LiveTripTracker(ride: ride, location: location)
            ride.liveTracker = tracker
            tracker.startTracking(plannedRouteWh: totalWh, usableCapacityWh: usableCapacityWh,
                                  capacityProvenance: capacityProvenance, segmentProfile: profile,
                                  returnLegWh: returnWh)
        }
    }

    private func end() {
        replanTask?.cancel()
        ride?.speechCoordinator.endRoute()
        if let tracker = ride?.liveTracker, tracker.isTracking { _ = tracker.stopTracking() }
        stages = []; plan = nil; lastFix = nil; offRouteCount = 0
        ride?.onValidatedFix = nil
        ride?.routeEnergyProfile = nil
        ride?.stop = nil
        ride?.nativeRoute = false
        ride?.guidanceID = nil
        ride?.hasNext = false
        ride?.navigate = nil
        ride?.camera = .unavailable(reason: "Tracking stopped")
    }

    private func next() {
        guard stages.indices.contains(index + 1) else { return }
        if walking && !returning && stages[index].back != nil { returning = true }
        else { index += 1; walking = false; returning = false }
        progress = nil; lastFix = nil; step = 0; offRouteCount = 0; replanTask?.cancel()
        publish()
    }

    private func update(_ here: GeoCoordinate, at date: Date, accuracy: Double = 15) {
        guard stages.indices.contains(index) else { return }
        lastFix = here
        let stage = stages[index]
        if here.distance(to: stage.rack) <= 18 {
            if returning { next(); return }
            if !walking && stage.walk != nil {
                walking = true; step = 0; offRouteCount = 0
                ride?.stop?.reachedRack = .measured(true, at: date)
            }
        }
        let path = walking ? (returning ? stage.back : stage.walk) : stage.ride
        let speedMPH = ride?.data.connected == true ? ride?.data.telemetry.speedMPH.live : nil
        if let path {
            progress = path.progress(at: here)
            let threshold = max(15, min(35, accuracy + 15))
            if path.steps.indices.contains(step), here.distance(to: path.steps[step].end) <= threshold {
                step += 1
            }
            if !walking, let progress, progress.deviationMeters > 40 {
                offRouteCount += 1
                if offRouteCount >= 2, lastReplanAt.map({ date.timeIntervalSince($0) >= 15 }) ?? true {
                    triggerReplan(from: here, at: date)
                }
            } else {
                offRouteCount = 0
            }
            let distToStep = path.steps.indices.contains(step) ? here.distance(to: path.steps[step].end) : nil
            let arrived = (here.distance(to: stage.rack) <= 18 && !walking && stage.walk == nil) ||
                (path.points.last.map { here.distance(to: $0) <= 18 } == true && (progress?.remainingFraction ?? 1) < 0.1)
            if arrived {
                ride?.speechCoordinator.handleArrival(
                    legIndex: index,
                    destination: returning ? stage.rackName : stage.stop.title,
                    hasNextStop: stages.indices.contains(index + 1)
                )
            } else {
                ride?.speechCoordinator.updateProgress(
                    stepIndex: step,
                    steps: path.steps,
                    distanceToStepMeters: distToStep,
                    speedMPH: speedMPH,
                    offRoute: !walking && offRouteCount >= 2
                )
            }
        }
        publish(now: date)
    }

    private func triggerReplan(from here: GeoCoordinate, at date: Date) {
        guard let replanHandler, let planID = plan?.id, stages.indices.contains(index) else { return }
        let targetIndex = index
        let targetStage = stages[targetIndex]
        lastReplanAt = date
        ride?.speechCoordinator.handleRerouting()
        replanTask?.cancel()
        replanTask = Task { [weak self] in
            guard let updated = await replanHandler(here, targetStage), !Task.isCancelled else { return }
            guard let self, self.plan?.id == planID, self.ride?.guidanceID == planID,
                  self.stages.indices.contains(targetIndex) else { return }
            self.stages[targetIndex] = updated
            if targetIndex == self.index && !self.walking {
                self.progress = self.lastFix.flatMap { updated.ride.progress(at: $0) }
                self.step = 0; self.offRouteCount = 0; self.publish()
                self.ride?.speechCoordinator.handleRouteUpdated(firstInstruction: updated.ride.steps.first?.instruction)
            }
        }
    }

    private func publish(now: Date = .now) {
        guard let ride, let plan, stages.indices.contains(index) else { return }
        let stage = stages[index]
        let visit = plan.visits[index]
        let walk = returning ? stage.back : stage.walk
        let reached: ProvenancedValue<Bool> = walking
            ? (ride.stop?.reachedRack ?? .unavailable(reason: "No fix"))
            : .unavailable(reason: "Rack arrival unconfirmed")
        let rideLeg = leg(stage.ride, walk: false)
        let remaining = progress?.remainingFraction ?? 1
        let seconds = walking ? (walk?.seconds ?? 0) * remaining
            : stage.ride.seconds * remaining + (walk?.seconds ?? 0)
        let eta: ProvenancedValue<Date> = lastFix != nil
            ? TripEngine.estimate(now.addingTimeInterval(seconds))
            : (returning ? visit.departure.map { $0.addingTimeInterval(stage.outbound) } : visit.arrival)
        let buffer: ProvenancedValue<Int> = {
            guard case .fixedDeadline(let deadline) = stage.stop.timing, let arrival = eta.value else {
                return .unavailable(reason: "No fixed deadline")
            }
            return TripEngine.estimate(Int((deadline.timeIntervalSince(arrival) / 60).rounded()))
        }()
        let recal = ride.liveTracker?.recalibration
        let hasRecal = (recal?.completedSegments ?? 0) > 0
        let arrivalPct = (hasRecal ? recal?.recalibratedArrivalSoC : nil) ?? visit.remainingSoCPercent
        let finalPct = (hasRecal ? recal?.recalibratedFinalSoC : nil)
            ?? plan.visits.last?.remainingSoCPercent ?? .unavailable(reason: "No final estimate")
        ride.stop = CockpitStop(
            rack: .init(title: stage.rackName, coordinate: stage.rack, optionID: nil, isRack: stage.rackID != nil),
            destination: returning ? stage.rackName : stage.stop.title,
            ride: rideLeg, walk: walk.map { leg($0, walk: true) },
            reachedRack: reached, eta: eta, arrivalPercent: arrivalPct,
            finalPercent: finalPct, roundTrip: stages.last?.rack == plan.origin, bufferMinutes: buffer)
        ride.hasNext = stages.indices.contains(index + 1)
    }

    private func leg(_ path: TripEngine.Path, walk: Bool) -> CockpitStop.Leg {
        let turn: ProvenancedValue<CockpitStop.Maneuver>
        if !walk && offRouteCount >= 2 {
            turn = TripEngine.estimate(.init(instruction: "Off route · Stop to review directions", symbol: "exclamationmark.triangle"))
        } else if walk == walking, let lastFix, let end = path.points.last,
                  lastFix.distance(to: end) <= 18, (progress?.remainingFraction ?? 1) < 0.1 {
            turn = TripEngine.estimate(.init(instruction: "Arrived", symbol: "flag.checkered"))
        } else if path.steps.indices.contains(step) {
            let text = path.steps[step].instruction
            turn = TripEngine.estimate(.init(instruction: text, symbol: symbol(for: text, walk: walk)))
        } else if step > 0 || path.miles == 0 {
            let instruction = walk && !returning ? "Next stop to return to the rack" : "End of this leg"
            turn = TripEngine.estimate(.init(instruction: instruction, symbol: "flag.checkered"))
        } else {
            turn = .unavailable(reason: "No further instructions")
        }
        let remainingMiles = walk == walking ? path.miles * (progress?.remainingFraction ?? 1) : path.miles
        return .init(turn: turn, segments: [.init(points: path.points,
            gradePercent: .unavailable(reason: "No elevation profile"))],
            distanceMiles: !walk && offRouteCount >= 2 ? .unavailable(reason: "Off route") : TripEngine.estimate(remainingMiles),
            kind: walk ? .betaWalking : .betaBicycle)
    }

    private func symbol(for instruction: String, walk: Bool) -> String {
        if walk { return "figure.walk" }
        let lower = instruction.lowercased()
        if lower.contains("u-turn") { return "arrow.uturn.left" }
        if lower.contains("left") { return "arrow.turn.up.left" }
        if lower.contains("right") { return "arrow.turn.up.right" }
        if lower.contains("roundabout") { return "arrow.triangle.turn.up.right.circle" }
        if lower.contains("merge") { return "arrow.merge" }
        if lower.contains("arrive") || lower.contains("destination") { return "flag.checkered" }
        return "arrow.up"
    }
}
