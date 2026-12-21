import Foundation
import Observation

@MainActor
@Observable
final class NavigationAnnouncementCoordinator {
    private let speaker: any NavigationSpeaking
    let haptics = HapticNavigationEngine()
    private var policy = ManeuverAnnouncementPolicy()
    private(set) var lastSpokenText: String?
    private var currentInstructionText: String?

    var settings: NavigationAudioSettings {
        NavigationAudioSettings.load()
    }

    init(speaker: (any NavigationSpeaking)? = nil) {
        self.speaker = speaker ?? AVNavigationSpeechService()
    }

    func startRoute(routeID: UUID, destination: String, firstInstruction: String?) {
        speaker.stopImmediately()
        currentInstructionText = firstInstruction
        guard let prompt = policy.startPrompt(routeID: routeID, destination: destination, firstInstruction: firstInstruction) else { return }
        speak(prompt, priority: .normal)
    }

    func updateProgress(
        stepIndex: Int,
        steps: [TripEngine.Path.Step],
        distanceToStepMeters: Double?,
        speedMPH: Double?,
        offRoute: Bool,
        roadControls: [RoadControlFeature] = [],
        currentDistanceAlongRouteMeters: Double? = nil
    ) {
        if offRoute {
            if let prompt = policy.offRoutePrompt() {
                haptics.play(.warningOrArrival)
                speak(prompt, priority: .alert)
            }
            return
        }
        if let back = policy.clearOffRoute() {
            speak(back, priority: .normal)
        }
        if let restored = policy.gpsRestored() {
            speak(restored, priority: .normal)
        }

        if steps.indices.contains(stepIndex) {
            currentInstructionText = steps[stepIndex].instruction
        }
        guard let distanceToStepMeters else { return }
        if let next = policy.nextAnnouncement(
            stepIndex: stepIndex,
            steps: steps,
            distanceToStepMeters: distanceToStepMeters,
            speedMPH: speedMPH,
            metric: settings.metric,
            roadControls: roadControls,
            currentDistanceAlongRouteMeters: currentDistanceAlongRouteMeters
        ) {
            if let cue = HapticNavigationEngine.cue(forInstruction: next.text) {
                haptics.play(cue)
            }
            speak(next.text, priority: next.priority)
        }
    }

    func handleRerouting() {
        haptics.play(.warningOrArrival)
        speak("Recalculating route.", priority: .alert)
    }

    func handleRerouteFailed() {
        haptics.play(.warningOrArrival)
        speak("Couldn't recalculate the route. Check your connection or stop to review.", priority: .alert)
    }

    func handleRackReached(rackName: String, destination: String, firstWalkInstruction: String?) {
        policy.beginLeg()
        currentInstructionText = firstWalkInstruction
        haptics.play(.warningOrArrival)
        speak(policy.rackReachedPrompt(rackName: rackName, destination: destination, firstWalkInstruction: firstWalkInstruction), priority: .immediate)
    }

    func handleLegStarted(destination: String, returningToRack: Bool, firstInstruction: String?) {
        policy.beginLeg()
        currentInstructionText = firstInstruction
        speak(policy.legStartedPrompt(destination: destination, returningToRack: returningToRack, firstInstruction: firstInstruction), priority: .immediate)
    }

    func handleRouteUpdated(firstInstruction: String?) {
        policy.reset()
        currentInstructionText = firstInstruction
        if let first = firstInstruction?.trimmingCharacters(in: .whitespacesAndNewlines), !first.isEmpty {
            speak("Route updated. \(first)", priority: .immediate)
        } else {
            speak("Route updated.", priority: .immediate)
        }
    }

    func handleGPSLost() {
        if let prompt = policy.gpsLostPrompt() {
            speak(prompt, priority: .alert)
        }
    }

    func handleArrival(legIndex: Int, destination: String, hasNextStop: Bool) {
        if let prompt = policy.arrivalPrompt(legIndex: legIndex, destination: destination, hasNextStop: hasNextStop) {
            speak(prompt, priority: .immediate)
        }
    }

    /// A new leg restarts its step numbering, so earlier announcements must not mute it.
    func beginLeg() {
        policy.beginLeg()
    }

    /// Stops the current utterance without forgetting what was already said.
    func cancelCurrentSpeech() {
        speaker.stopImmediately()
    }

    func repeatCurrentInstruction() {
        guard let text = currentInstructionText ?? lastSpokenText else { return }
        speak(text, priority: .immediate)
    }

    func previewVoice() {
        speak("In 300 feet, turn right onto N University Dr, then continue onto College Ave.", priority: .immediate)
    }

    func endRoute() {
        speaker.stopImmediately()
        policy.reset()
        currentInstructionText = nil
        lastSpokenText = nil
    }

    private func speak(_ text: String, priority: SpeechPriority) {
        let current = settings
        guard current.mode != .muted else { return }
        lastSpokenText = text
        speaker.speak(text, priority: priority, settings: current)
    }
}
