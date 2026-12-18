import AVFoundation
import Foundation

enum SpeechPriority: Sendable {
    case normal
    case alert
    case immediate
}

@MainActor
protocol NavigationSpeaking: AnyObject {
    var isSpeaking: Bool { get }
    func speak(_ text: String, priority: SpeechPriority, settings: NavigationAudioSettings)
    func stopImmediately()
}

@MainActor
final class AVNavigationSpeechService: NSObject, NavigationSpeaking, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    private var audioSessionActive = false
    private var currentUtteranceID: ObjectIdentifier?
    private var releaseTask: Task<Void, Never>?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    var isSpeaking: Bool { synthesizer.isSpeaking }

    override init() {
        super.init()
        synthesizer.delegate = self
        registerNotifications()
    }

    deinit {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func speak(_ text: String, priority: SpeechPriority, settings: NavigationAudioSettings) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, settings.mode != .muted else { return }
        if settings.mode == .alertsOnly && priority == .normal { return }

        if priority == .immediate && synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        // Alerts such as off-route or GPS loss replace a turn prompt that is already stale.
        if priority == .alert && synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .word)
        }

        releaseTask?.cancel()
        activateAudioSession(duckOtherAudio: settings.duckOtherAudio)
        let spokenText = NavigationSpeechFormatter.format(trimmed)
        let utterance = AVSpeechUtterance(string: spokenText)
        utterance.voice = NavigationVoiceCatalog.bestVoice(preferredID: settings.voiceIdentifier)
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, settings.speechRate))
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        // Brief lead-in prevents Bluetooth headphones from clipping the first syllable.
        utterance.preUtteranceDelay = 0.05
        utterance.postUtteranceDelay = 0.05
        currentUtteranceID = ObjectIdentifier(utterance)
        synthesizer.speak(utterance)
    }

    func stopImmediately() {
        currentUtteranceID = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        deactivateAudioSession()
    }

    private func activateAudioSession(duckOtherAudio: Bool) {
        let session = AVAudioSession.sharedInstance()
        let options: AVAudioSession.CategoryOptions = duckOtherAudio
            // Lower podcasts and music under the prompt instead of pausing them.
            ? [.duckOthers, .mixWithOthers]
            : [.mixWithOthers]
        do {
            try session.setCategory(.playback, mode: .voicePrompt, options: options)
            if !audioSessionActive {
                try session.setActive(true)
                audioSessionActive = true
            }
        } catch {
            // Continue gracefully if audio session cannot be configured (e.g., simulator/call).
        }
    }

    /// The session stays busy briefly after speech stops; retry so music never stays ducked.
    private func deactivateAudioSession() {
        releaseTask?.cancel()
        guard audioSessionActive, !releaseAudioSession() else { return }
        releaseTask = Task { [weak self] in
            for _ in 0..<10 {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                if self?.releaseAudioSession() != false { return }
            }
        }
    }

    private func releaseAudioSession() -> Bool {
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
            audioSessionActive = false
            return true
        } catch {
            return false
        }
    }

    private func finished(_ id: ObjectIdentifier) {
        // A cancelled earlier prompt must not release the session under the new one.
        guard id == currentUtteranceID else { return }
        currentUtteranceID = nil
        deactivateAudioSession()
    }

    private func registerNotifications() {
        let center = NotificationCenter.default
        let interruption = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            MainActor.assumeIsolated {
                guard let self, let typeRaw,
                      let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
                if type == .began {
                    self.stopImmediately()
                }
            }
        }
        let routeChange = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated {
                guard let self, let reasonRaw,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else { return }
                if reason == .oldDeviceUnavailable && !self.synthesizer.isSpeaking {
                    self.deactivateAudioSession()
                }
            }
        }
        observers = [interruption, routeChange]
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in self?.finished(id) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in self?.finished(id) }
    }
}
