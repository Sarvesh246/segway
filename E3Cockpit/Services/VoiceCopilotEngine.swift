import AVFoundation
import Foundation
import Observation
#if canImport(Speech)
import Speech
#endif

/// Hands-free voice input (SFSpeechRecognizer) and optional spoken readback (AVSpeechSynthesizer) for Copilot.
@MainActor
@Observable
final class VoiceCopilotEngine {
    static let readbackKey = "copilot.voice.readback"

    private let defaults: UserDefaults
    private let synthesizer = AVSpeechSynthesizer()
    #if canImport(Speech)
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    #endif

    private(set) var isListening = false
    private(set) var transcript = ""
    private(set) var errorMessage: String?

    var spokenReadbackEnabled: Bool {
        didSet { defaults.set(spokenReadbackEnabled, forKey: Self.readbackKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.spokenReadbackEnabled = defaults.object(forKey: Self.readbackKey) as? Bool ?? true
    }

    func toggleListening(onFinalTranscript: @escaping (String) -> Void) {
        if isListening {
            stopListening(commit: onFinalTranscript)
        } else {
            Task { await startListening(onFinalTranscript: onFinalTranscript) }
        }
    }

    func speakIfEnabled(_ text: String) {
        guard spokenReadbackEnabled else { return }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: cleaned)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.04
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func startListening(onFinalTranscript: @escaping (String) -> Void) async {
        errorMessage = nil
        transcript = ""
        #if canImport(Speech)
        let authorized = await requestPermissions()
        guard authorized else {
            errorMessage = "Enable Speech Recognition & Microphone in Settings to use Voice Copilot."
            return
        }
        guard let recognizer, recognizer.isAvailable else {
            errorMessage = "Speech recognition is temporarily unavailable."
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            recognitionRequest = request

            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
                request?.append(buffer)
            }

            audioEngine.prepare()
            try audioEngine.start()
            isListening = true

            recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let result {
                        self.transcript = result.bestTranscription.formattedString
                        if result.isFinal {
                            self.stopListening(commit: onFinalTranscript)
                        }
                    }
                    if error != nil, self.isListening {
                        self.stopListening(commit: onFinalTranscript)
                    }
                }
            }
        } catch {
            errorMessage = "Could not start microphone."
            stopListening(commit: nil)
        }
        #else
        errorMessage = "Voice recognition unavailable on this platform."
        #endif
    }

    func stopListening(commit: ((String) -> Void)? = nil) {
        #if canImport(Speech)
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        #endif
        isListening = false
        let final = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if let commit, !final.isEmpty {
            commit(final)
        }
    }

    #if canImport(Speech)
    private func requestPermissions() async -> Bool {
        let speechOK = await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
        guard speechOK else { return false }
        return await withCheckedContinuation { cont in
            AVAudioApplication.requestRecordPermission { granted in
                cont.resume(returning: granted)
            }
        }
    }
    #endif
}
