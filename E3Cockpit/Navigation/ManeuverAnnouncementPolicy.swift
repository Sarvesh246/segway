import Foundation

enum AnnouncementStage: Hashable, Sendable {
    case advance
    case prepare
    case immediate
}

struct ManeuverAnnouncementPolicy: Sendable {
    private var spokenStages: [Int: Set<AnnouncementStage>] = [:]
    private var startedRouteID: UUID?
    private var announcedOffRoute = false
    private var announcedGPSLoss = false
    private var announcedArrivalLeg: Int?

    mutating func reset(routeID: UUID? = nil) {
        spokenStages.removeAll()
        startedRouteID = routeID
        announcedOffRoute = false
        announcedGPSLoss = false
        announcedArrivalLeg = nil
    }

    mutating func beginLeg() {
        spokenStages.removeAll()
        announcedOffRoute = false
        announcedArrivalLeg = nil
    }

    mutating func startPrompt(routeID: UUID, destination: String, firstInstruction: String?) -> String? {
        guard startedRouteID != routeID else { return nil }
        reset(routeID: routeID)
        if let first = firstInstruction?.trimmingCharacters(in: .whitespacesAndNewlines), !first.isEmpty {
            return "Starting route to \(destination). \(first)"
        }
        return "Starting route to \(destination)."
    }

    mutating func offRoutePrompt() -> String? {
        guard !announcedOffRoute else { return nil }
        announcedOffRoute = true
        return "You're off the route."
    }

    mutating func clearOffRoute() -> String? {
        guard announcedOffRoute else { return nil }
        announcedOffRoute = false
        return "Back on route."
    }

    mutating func gpsLostPrompt() -> String? {
        guard !announcedGPSLoss else { return nil }
        announcedGPSLoss = true
        return "GPS signal lost. Pause or check your route when signal returns."
    }

    mutating func gpsRestored() -> String? {
        guard announcedGPSLoss else { return nil }
        announcedGPSLoss = false
        return "GPS signal restored."
    }

    mutating func rackReachedPrompt(rackName: String, destination: String, firstWalkInstruction: String?) -> String {
        if let first = firstWalkInstruction?.trimmingCharacters(in: .whitespacesAndNewlines), !first.isEmpty {
            return "Park at \(rackName), then walk to \(destination). \(first)"
        }
        return "Park at \(rackName), then walk to \(destination)."
    }

    mutating func legStartedPrompt(destination: String, returningToRack: Bool, firstInstruction: String?) -> String {
        let lead = returningToRack ? "Walking back to \(destination)." : "Next stop: \(destination)."
        if let first = firstInstruction?.trimmingCharacters(in: .whitespacesAndNewlines), !first.isEmpty {
            return "\(lead) \(first)"
        }
        return lead
    }

    mutating func arrivalPrompt(legIndex: Int, destination: String, hasNextStop: Bool) -> String? {
        guard announcedArrivalLeg != legIndex else { return nil }
        announcedArrivalLeg = legIndex
        if hasNextStop {
            return "You've arrived at \(destination). Tap Next stop when ready to continue."
        }
        return "You've arrived at \(destination)."
    }

    mutating func nextAnnouncement(
        stepIndex: Int,
        steps: [TripEngine.Path.Step],
        distanceToStepMeters: Double,
        speedMPH: Double?,
        metric: Bool,
        roadControls: [RoadControlFeature] = [],
        currentDistanceAlongRouteMeters: Double? = nil
    ) -> (text: String, priority: SpeechPriority)? {
        guard steps.indices.contains(stepIndex), distanceToStepMeters.isFinite, distanceToStepMeters >= 0 else {
            return nil
        }
        let instruction = steps[stepIndex].instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty else { return nil }

        let mph = max(2.0, min(25.0, speedMPH ?? 10.0))
        let mps = mph * 0.44704
        let advanceThreshold = max(120.0, min(400.0, mps * 18.0))
        let prepareThreshold = max(45.0, min(140.0, mps * 7.0))
        let immediateThreshold = max(18.0, min(45.0, mps * 2.5))

        var spoken = spokenStages[stepIndex] ?? []
        let landmark = landmarkCue(
            stepEnd: steps[stepIndex].end,
            distanceToStepMeters: distanceToStepMeters,
            roadControls: roadControls,
            currentAlongMeters: currentDistanceAlongRouteMeters
        )
        let nextTurn: (text: String, distanceMeters: Double)? = {
            guard steps.indices.contains(stepIndex + 1) else { return nil }
            let d = steps[stepIndex].end.distance(to: steps[stepIndex + 1].end)
            guard d > 0 && d <= 150 else { return nil }
            let nextText = steps[stepIndex + 1].instruction.trimmingCharacters(in: .whitespacesAndNewlines)
            return nextText.isEmpty ? nil : (nextText, d)
        }()

        if distanceToStepMeters <= immediateThreshold && !spoken.contains(.immediate) {
            spoken.insert(.immediate)
            spoken.insert(.prepare)
            spoken.insert(.advance)
            spokenStages[stepIndex] = spoken
            let lead = applyImmediateLandmark(instruction, landmark: landmark)
            if let nextTurn {
                if nextTurn.distanceMeters <= 60 {
                    return ("\(lead), then \(lowercaseLead(nextTurn.text)).", .immediate)
                }
                let nextDist = formatDistance(nextTurn.distanceMeters, metric: metric)
                return ("\(lead), then in \(nextDist), \(lowercaseLead(nextTurn.text)).", .immediate)
            }
            return (lead, .immediate)
        }

        if distanceToStepMeters <= prepareThreshold && !spoken.contains(.prepare) {
            spoken.insert(.prepare)
            spoken.insert(.advance)
            spokenStages[stepIndex] = spoken
            let dist = formatDistance(distanceToStepMeters, metric: metric)
            let phrase = applyAdvanceLandmark(instruction, dist: dist, landmark: landmark)
            if let nextTurn, nextTurn.distanceMeters <= 60 {
                return ("\(phrase), then \(lowercaseLead(nextTurn.text)).", .normal)
            }
            return ("\(phrase).", .normal)
        }

        if distanceToStepMeters <= advanceThreshold && distanceToStepMeters > prepareThreshold && !spoken.contains(.advance) {
            spoken.insert(.advance)
            spokenStages[stepIndex] = spoken
            let dist = formatDistance(distanceToStepMeters, metric: metric)
            let phrase = applyAdvanceLandmark(instruction, dist: dist, landmark: landmark)
            return ("\(phrase).", .normal)
        }

        return nil
    }

    private enum LandmarkCue {
        case passOneLightThenTurnAtNextLight
        case turnAtLight
        case turnAtStopSign
    }

    private func landmarkCue(
        stepEnd: GeoCoordinate,
        distanceToStepMeters: Double,
        roadControls: [RoadControlFeature],
        currentAlongMeters: Double?
    ) -> LandmarkCue? {
        guard !roadControls.isEmpty else { return nil }
        let signals = roadControls.filter { $0.kind == .trafficSignal }
        let stops = roadControls.filter { $0.kind == .stopSign }

        let signalAtTurn = signals.first { $0.coordinate.distance(to: stepEnd) <= 30 }
        if let signalAtTurn {
            if let currentAlongMeters, distanceToStepMeters > 45 {
                let between = signals.filter {
                    $0.id != signalAtTurn.id
                        && $0.distanceAlongRouteMeters > currentAlongMeters + 15
                        && $0.distanceAlongRouteMeters < signalAtTurn.distanceAlongRouteMeters - 25
                }
                if between.count == 1 {
                    return .passOneLightThenTurnAtNextLight
                }
            }
            return .turnAtLight
        }

        if stops.contains(where: { $0.coordinate.distance(to: stepEnd) <= 25 }) {
            return .turnAtStopSign
        }
        return nil
    }

    private func applyAdvanceLandmark(_ instruction: String, dist: String, landmark: LandmarkCue?) -> String {
        switch landmark {
        case .passOneLightThenTurnAtNextLight:
            return "Pass this light, then at the next light, \(lowercaseLead(instruction))"
        case .turnAtLight:
            return "In \(dist), \(lowercaseLead(instruction)) at the light"
        case .turnAtStopSign:
            return "In \(dist), \(lowercaseLead(instruction)) at the stop sign"
        case .none:
            return "In \(dist), \(lowercaseLead(instruction))"
        }
    }

    private func applyImmediateLandmark(_ instruction: String, landmark: LandmarkCue?) -> String {
        switch landmark {
        case .turnAtLight, .passOneLightThenTurnAtNextLight:
            return "\(instruction) at the light"
        case .turnAtStopSign:
            return "\(instruction) at the stop sign"
        case .none:
            return instruction
        }
    }

    func formatDistance(_ meters: Double, metric: Bool) -> String {
        if metric {
            if meters >= 950 {
                let km = (meters / 1000.0 * 10).rounded() / 10
                return km == 1.0 ? "1 kilometer" : "\(String(format: "%.1f", km)) kilometers"
            }
            let rounded = max(20, Int((meters / 10.0).rounded()) * 10)
            return "\(rounded) meters"
        } else {
            let feet = meters * 3.28084
            if feet >= 1320 {
                let miles = meters / EnergyPredictor.metersPerMile
                if miles >= 0.45 && miles <= 0.55 { return "half a mile" }
                let rounded = (miles * 10).rounded() / 10
                return rounded == 1.0 ? "1 mile" : "\(String(format: "%.1f", rounded)) miles"
            }
            let roundedFeet = max(50, Int((feet / 50.0).rounded()) * 50)
            return "\(roundedFeet) feet"
        }
    }

    private func lowercaseLead(_ text: String) -> String {
        guard let first = text.first else { return text }
        if text.hasPrefix("U-turn") || text.hasPrefix("I-") { return text }
        return String(first).lowercased() + text.dropFirst()
    }
}
