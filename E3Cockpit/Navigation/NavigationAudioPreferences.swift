import AVFoundation
import Foundation

enum VoiceGuidanceMode: String, CaseIterable, Codable, Sendable {
    case full
    case alertsOnly
    case muted

    var label: String {
        switch self {
        case .full: "On"
        case .alertsOnly: "Alerts only"
        case .muted: "Muted"
        }
    }

    var icon: String {
        switch self {
        case .full: "speaker.wave.2.fill"
        case .alertsOnly: "bell.badge.fill"
        case .muted: "speaker.slash.fill"
        }
    }
}

struct NavigationAudioSettings: Equatable, Sendable {
    var mode: VoiceGuidanceMode = .full
    var voiceIdentifier: String? = nil
    var speechRate: Float = AVSpeechUtteranceDefaultSpeechRate
    var duckOtherAudio: Bool = true
    var metric: Bool = false

    static func load(from defaults: UserDefaults = .standard) -> Self {
        let rawMode = defaults.string(forKey: "nav.audio.mode") ?? VoiceGuidanceMode.full.rawValue
        let mode = VoiceGuidanceMode(rawValue: rawMode) ?? .full
        let voiceID = defaults.string(forKey: "nav.audio.voiceID")
        // Settings stores this as a Double; `as? Float` would reject most of those values.
        let storedRate = (defaults.object(forKey: "nav.audio.rate") as? NSNumber)?.floatValue
        let rate = storedRate ?? AVSpeechUtteranceDefaultSpeechRate
        let duck = defaults.object(forKey: "nav.audio.duck") as? Bool ?? true
        let metric = defaults.bool(forKey: "controls.metric")
        return Self(mode: mode, voiceIdentifier: voiceID, speechRate: rate, duckOtherAudio: duck, metric: metric)
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: "nav.audio.mode")
        defaults.set(voiceIdentifier, forKey: "nav.audio.voiceID")
        defaults.set(speechRate, forKey: "nav.audio.rate")
        defaults.set(duckOtherAudio, forKey: "nav.audio.duck")
    }
}

enum NavigationVoiceCatalog {
    struct Option: Identifiable, Hashable, Sendable {
        let id: String
        let name: String
        let qualityLabel: String
        let isSiri: Bool
        let isPersonalVoice: Bool
    }

    static func personalVoiceStatus() -> AVSpeechSynthesizer.PersonalVoiceAuthorizationStatus {
        AVSpeechSynthesizer.personalVoiceAuthorizationStatus
    }

    static func requestPersonalVoiceAuthorization() async -> AVSpeechSynthesizer.PersonalVoiceAuthorizationStatus {
        await withCheckedContinuation { continuation in
            AVSpeechSynthesizer.requestPersonalVoiceAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    static func hasHighQualityVoice(locale: Locale = .current) -> Bool {
        let lang = locale.language.languageCode?.identifier ?? "en"
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(lang) || $0.voiceTraits.contains(.isPersonalVoice) }
            .contains { voice in
                voice.voiceTraits.contains(.isPersonalVoice)
                    || isSiriVoice(voice)
                    || voice.quality == .enhanced
                    || voice.quality == .premium
            }
    }

    static func availableOptions(locale: Locale = .current) -> [Option] {
        let lang = locale.language.languageCode?.identifier ?? "en"
        let voices = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(lang) || $0.voiceTraits.contains(.isPersonalVoice) }
            .sorted { rank($0, locale: locale) > rank($1, locale: locale) }
        return voices.map { v in
            let personal = v.voiceTraits.contains(.isPersonalVoice)
            let siri = !personal && isSiriVoice(v)
            let quality: String = switch v.quality {
            case .premium: "Premium"
            case .enhanced: "Enhanced"
            default: "Standard"
            }
            let label = personal ? "Personal Voice" : (siri ? "Siri · \(quality)" : quality)
            return Option(id: v.identifier, name: v.name, qualityLabel: label, isSiri: siri, isPersonalVoice: personal)
        }
    }

    static func bestVoice(preferredID: String?, locale: Locale = .current) -> AVSpeechSynthesisVoice? {
        if let preferredID, !preferredID.isEmpty, let exact = AVSpeechSynthesisVoice(identifier: preferredID) {
            return exact
        }
        let lang = locale.language.languageCode?.identifier ?? "en"
        let candidates = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(lang) || $0.voiceTraits.contains(.isPersonalVoice) }
        if let best = candidates.max(by: { rank($0, locale: locale) < rank($1, locale: locale) }) {
            return best
        }
        return AVSpeechSynthesisVoice(language: locale.identifier) ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    private static func isSiriVoice(_ voice: AVSpeechSynthesisVoice) -> Bool {
        let id = voice.identifier.lowercased()
        let name = voice.name.lowercased()
        return id.contains("siri") || name.contains("siri")
    }

    private static func rank(_ voice: AVSpeechSynthesisVoice, locale: Locale) -> Int {
        var score = 0
        if voice.voiceTraits.contains(.isPersonalVoice) { score += 1200 }
        if isSiriVoice(voice) { score += 1000 }
        switch voice.quality {
        case .premium: score += 300
        case .enhanced: score += 200
        default: score += 100
        }
        if voice.language == locale.identifier { score += 50 }
        else if voice.language == "en-US" { score += 20 }
        return score
    }
}
