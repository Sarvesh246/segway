import Foundation
#if canImport(CoreHaptics)
import CoreHaptics
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Pocket / handlebar-free tactile navigation patterns using CoreHaptics.
/// - Right turn: two crisp taps
/// - Left turn: long-short pulse
/// - Off-route / steep grade / rack arrival: triple pulse
@MainActor
final class HapticNavigationEngine {
    enum Cue: String, Equatable, Sendable {
        case turnRight
        case turnLeft
        case warningOrArrival
    }

    static let enabledKey = "nav.haptic.enabled"

    #if canImport(CoreHaptics)
    private var engine: CHHapticEngine?
    #endif
    private var lastCueAt: Date = .distantPast
    private let defaults: UserDefaults

    var isEnabled: Bool {
        get { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.enabledKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func play(_ cue: Cue, now: Date = .now) {
        guard isEnabled else { return }
        guard now.timeIntervalSince(lastCueAt) >= 1.5 else { return }
        lastCueAt = now

        #if canImport(CoreHaptics)
        if CHHapticEngine.capabilitiesForHardware().supportsHaptics {
            do {
                try ensureEngine()
                let pattern = try Self.makePattern(for: cue)
                let player = try engine?.makePlayer(with: pattern)
                try player?.start(atTime: CHHapticTimeImmediate)
                return
            } catch {
                // Fall back to UIImpactFeedbackGenerator below.
            }
        }
        #endif

        #if canImport(UIKit)
        let style: UIImpactFeedbackGenerator.FeedbackStyle = (cue == .warningOrArrival) ? .heavy : .medium
        UIImpactFeedbackGenerator(style: style).impactOccurred()
        #endif
    }

    static func cue(forInstruction instruction: String) -> Cue? {
        let lower = instruction.lowercased()
        if lower.contains("right") { return .turnRight }
        if lower.contains("left") { return .turnLeft }
        if lower.contains("arrive") || lower.contains("rack") || lower.contains("steep") || lower.contains("off route") {
            return .warningOrArrival
        }
        return nil
    }

    #if canImport(CoreHaptics)
    private func ensureEngine() throws {
        if engine == nil {
            let newEngine = try CHHapticEngine()
            newEngine.resetHandler = { [weak self] in
                Task { @MainActor in
                    try? self?.engine?.start()
                }
            }
            engine = newEngine
        }
        try engine?.start()
    }

    private static func makePattern(for cue: Cue) throws -> CHHapticPattern {
        let events: [CHHapticEvent]
        switch cue {
        case .turnRight:
            // Two crisp taps
            events = [
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.95),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.9)
                    ],
                    relativeTime: 0.0
                ),
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.95),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.9)
                    ],
                    relativeTime: 0.16
                )
            ]
        case .turnLeft:
            // Long-short pulse
            events = [
                CHHapticEvent(
                    eventType: .hapticContinuous,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.85),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.4)
                    ],
                    relativeTime: 0.0,
                    duration: 0.28
                ),
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.95),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.85)
                    ],
                    relativeTime: 0.40
                )
            ]
        case .warningOrArrival:
            // Triple pulse
            events = [0.0, 0.16, 0.32].map { offset in
                CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 1.0),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.8)
                    ],
                    relativeTime: offset
                )
            }
        }
        return try CHHapticPattern(events: events, parameters: [])
    }
    #endif
}
