import Foundation

@MainActor
final class RouteGuidance {
    private weak var ride: CockpitRide?
    let location: any TripPositioning
    let roadControlFetcher: any RoadControlFetching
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
    private var roadControls: [RoadControlFeature] = []
    private var roadControlTask: Task<Void, Never>?

    init(
        ride: CockpitRide,
        location: any TripPositioning,
        roadControlFetcher: any RoadControlFetching = OverpassRoadControlClient()
    ) {
        self.ride = ride
        self.location = location
        self.roadControlFetcher = roadControlFetcher
    }

    func start(_ plan: MultiStopPlan, stages: [TripEngine.Stage], native: Bool = false,
               usableCapacityWh: Double = EnergyPredictor.priorCapacityWh,
               capacityProvenance: DataProvenance = .estimated(confidence: 0, sampleCount: 0)) {
        guard let ride, !ride.data.moving, !stages.isEmpty, plan.visits.count == stages.count else { return }
        if let last = plan.visits.last {
            ride.predictedTrip = TripMetrics(arrival: last.arrival, energyWh: plan.totalEnergyWh,
                                             arrivalSoCPercent: last.remainingSoCPercent)
        }
        let totalWh = plan.totalEnergyWh.value
        let profile = Self.energyProfile(stages, totalWh: totalWh)
        let returnWh = (stages.last?.stop.title == "Return to start" ? profile.last?.wh : nil)
        ride.routeEnergyProfile = .init(plannedRouteWh: totalWh, segmentProfile: profile, returnLegWh: returnWh,
                                        usableCapacityWh: usableCapacityWh, capacityProvenance: capacityProvenance)
        ride.nativeRoute = native
        self.plan = plan
        self.stages = stages
        index = 0; walking = false; returning = false; step = 0
        ride.arrivedAtFinalStop = false
        ride.requestReroute = replanHandler == nil ? nil : { [weak self] in
            guard let self, let here = self.lastFix else { return }
            self.triggerReplan(from: here, at: .now)
        }
        progress = nil; lastFix = nil; offRouteCount = 0; lastReplanAt = nil
        replanTask?.cancel()
        loadRoadControls(for: stages[0].ride.points, planID: plan.id, legIndex: 0)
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
        replanTask?.cancel(); roadControlTask?.cancel(); roadControls = []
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
        ride?.requestReroute = nil
        ride?.camera = .unavailable(reason: "Tracking stopped")
    }

    private func next() {
        guard stages.indices.contains(index) else { return }
        if walking && !returning && stages[index].back != nil {
            returning = true
        } else if stages.indices.contains(index + 1) {
            index += 1; walking = false; returning = false
            ride?.liveTracker?.activeLeg = index
        } else {
            return
        }
        let nextStage = stages[index]
        let nextPath = walking ? (returning ? nextStage.back : nextStage.walk) : nextStage.ride
        let nextDestination = returning ? nextStage.rackName : nextStage.stop.title
        ride?.speechCoordinator.handleLegStarted(
            destination: nextDestination,
            returningToRack: returning,
            firstInstruction: nextPath?.steps.first?.instruction
        )
        progress = nil; lastFix = nil; step = 0; offRouteCount = 0; replanTask?.cancel()
        if !walking, let planID = plan?.id {
            loadRoadControls(for: nextStage.ride.points, planID: planID, legIndex: index)
        } else {
            roadControlTask?.cancel(); roadControls = []
        }
        publish()
    }

    private func update(_ here: GeoCoordinate, at date: Date, accuracy: Double = 15) {
        guard stages.indices.contains(index) else { return }
        lastFix = here
        let stage = stages[index]
        if here.distance(to: stage.rack) <= 18 {
            if returning && stages.indices.contains(index + 1) { next(); return }
            // The ride itself is complete once the last rack is reached.
            if !returning && index == stages.count - 1 { ride?.arrivedAtFinalStop = true }
            if !walking && stage.walk != nil {
                walking = true; step = 0; offRouteCount = 0
                ride?.speechCoordinator.handleRackReached(
                    rackName: stage.rackName,
                    destination: stage.stop.title,
                    firstWalkInstruction: stage.walk?.steps.first?.instruction
                )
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
            // A turn passed between fixes must not freeze the instructions for the rest of the ride.
            if let progress, progress.deviationMeters <= threshold {
                while path.steps.indices.contains(step + 1),
                      let atEnd = path.remainingFraction(atStepEnd: path.steps[step]),
                      progress.remainingFraction < atEnd - 0.02 {
                    step += 1
                }
            }
            if !walking, let progress, progress.deviationMeters > 40 {
                // Rerouting is a paid request, so the rider asks for it from the banner.
                offRouteCount += 1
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
                let alongMeters: Double? = (!walking && progress != nil)
                    ? max(0, (1.0 - (progress?.remainingFraction ?? 1.0)) * path.miles * EnergyPredictor.metersPerMile)
                    : nil
                ride?.speechCoordinator.updateProgress(
                    stepIndex: step,
                    steps: path.steps,
                    distanceToStepMeters: distToStep,
                    speedMPH: speedMPH,
                    offRoute: !walking && offRouteCount >= 2,
                    roadControls: walking ? [] : roadControls,
                    currentDistanceAlongRouteMeters: alongMeters
                )
            }
        }
        ride?.offRoute = !walking && offRouteCount >= 2
        publish(now: date)
    }

    private func triggerReplan(from here: GeoCoordinate, at date: Date) {
        guard !walking, let replanHandler, let planID = plan?.id, stages.indices.contains(index),
              lastReplanAt.map({ date.timeIntervalSince($0) >= 15 }) ?? true else { return }
        let targetIndex = index
        let targetStage = stages[targetIndex]
        lastReplanAt = date
        ride?.speechCoordinator.handleRerouting()
        replanTask?.cancel()
        replanTask = Task { [weak self] in
            guard let updated = await replanHandler(here, targetStage), !Task.isCancelled else {
                if !Task.isCancelled {
                    self?.ride?.speechCoordinator.handleRerouteFailed()
                }
                return
            }
            guard let self, self.plan?.id == planID, self.ride?.guidanceID == planID,
                  self.stages.indices.contains(targetIndex) else { return }
            self.stages[targetIndex] = updated
            self.rebuildEnergyProfile()
            if targetIndex == self.index && !self.walking {
                self.progress = self.lastFix.flatMap { updated.ride.progress(at: $0) }
                self.step = 0; self.offRouteCount = 0; self.publish()
                self.loadRoadControls(for: updated.ride.points, planID: planID, legIndex: targetIndex)
                self.ride?.speechCoordinator.handleRouteUpdated(firstInstruction: updated.ride.steps.first?.instruction)
            }
        }
    }

    private func loadRoadControls(for points: [GeoCoordinate], planID: UUID, legIndex: Int) {
        roadControlTask?.cancel()
        roadControls = []
        let fetcher = roadControlFetcher
        roadControlTask = Task { [weak self] in
            let fetched = await fetcher.fetchControls(along: points)
            guard !Task.isCancelled, let self, self.plan?.id == planID,
                  self.index == legIndex, !self.walking else { return }
            self.roadControls = fetched
        }
    }

    /// A new path changes leg lengths, so the live recalibration needs matching distances.
    private func rebuildEnergyProfile() {
        guard let ride, let profile = ride.routeEnergyProfile, let totalWh = profile.plannedRouteWh else { return }
        let segments = Self.energyProfile(stages, totalWh: totalWh)
        ride.routeEnergyProfile = .init(plannedRouteWh: totalWh, segmentProfile: segments,
                                        returnLegWh: profile.returnLegWh,
                                        usableCapacityWh: profile.usableCapacityWh,
                                        capacityProvenance: profile.capacityProvenance)
        ride.liveTracker?.replaceSegmentProfile(segments)
    }

    private static func energyProfile(_ stages: [TripEngine.Stage], totalWh: Double?) -> [(endMeters: Double, wh: Double)] {
        let totalMeters = stages.reduce(0.0) { $0 + $1.ride.miles * EnergyPredictor.metersPerMile }
        guard let totalWh, totalMeters > 0 else { return [] }
        var cumulative = 0.0
        return stages.map { stage in
            let meters = stage.ride.miles * EnergyPredictor.metersPerMile
            cumulative += meters
            return (endMeters: cumulative, wh: totalWh * (meters / totalMeters))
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
        // Keep the planned figure whenever recalibration has nothing usable to replace it with.
        let arrivalPct = (hasRecal ? recal?.recalibratedArrivalSoC : nil).flatMap { $0.value == nil ? nil : $0 }
            ?? visit.remainingSoCPercent
        let finalPct = (hasRecal ? recal?.recalibratedFinalSoC : nil).flatMap { $0.value == nil ? nil : $0 }
            ?? plan.visits.last?.remainingSoCPercent ?? .unavailable(reason: "No final estimate")
        ride.stop = CockpitStop(
            rack: .init(title: stage.rackName, coordinate: stage.rack, optionID: nil, isRack: stage.rackID != nil),
            destination: returning ? stage.rackName : stage.stop.title,
            ride: rideLeg, walk: walk.map { leg($0, walk: true) },
            reachedRack: reached, eta: eta, arrivalPercent: arrivalPct,
            finalPercent: finalPct, roundTrip: stages.last?.rack == plan.origin, bufferMinutes: buffer)
        ride.hasNext = stages.indices.contains(index + 1) || (walking && !returning && stage.back != nil)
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
