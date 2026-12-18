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

    mutating func clearOffRoute() {
        announcedOffRoute = false
    }

    mutating func gpsLostPrompt() -> String? {
        guard !announcedGPSLoss else { return nil }
        announcedGPSLoss = true
        return "GPS signal lost. Pause or check your route when signal returns."
    }

    mutating func gpsRestored() {
        announcedGPSLoss = false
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
        metric: Bool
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
        let nextInstruction: String? = {
            guard steps.indices.contains(stepIndex + 1) else { return nil }
            let d = steps[stepIndex].end.distance(to: steps[stepIndex + 1].end)
            guard d > 0 && d <= 60 else { return nil }
            let nextText = steps[stepIndex + 1].instruction.trimmingCharacters(in: .whitespacesAndNewlines)
            return nextText.isEmpty ? nil : nextText
        }()

        if distanceToStepMeters <= immediateThreshold && !spoken.contains(.immediate) {
            spoken.insert(.immediate)
            spoken.insert(.prepare)
            spoken.insert(.advance)
            spokenStages[stepIndex] = spoken
            if let nextInstruction {
                return ("\(instruction), then \(lowercaseLead(nextInstruction)).", .immediate)
            }
            return (instruction, .immediate)
        }

        if distanceToStepMeters <= prepareThreshold && !spoken.contains(.prepare) {
            spoken.insert(.prepare)
            spoken.insert(.advance)
            spokenStages[stepIndex] = spoken
            let dist = formatDistance(distanceToStepMeters, metric: metric)
            return ("In \(dist), \(lowercaseLead(instruction)).", .normal)
        }

        if distanceToStepMeters <= advanceThreshold && distanceToStepMeters > prepareThreshold && !spoken.contains(.advance) {
            spoken.insert(.advance)
            spokenStages[stepIndex] = spoken
            let dist = formatDistance(distanceToStepMeters, metric: metric)
            return ("In \(dist), \(lowercaseLead(instruction)).", .normal)
        }

        return nil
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
