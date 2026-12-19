import AVFoundation
import SwiftUI

struct NavigationAudioSettingsCard: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    @AppStorage("nav.audio.mode") private var modeRaw = VoiceGuidanceMode.full.rawValue
    @AppStorage("nav.audio.voiceID") private var voiceID = ""
    @AppStorage("nav.audio.rate") private var speechRate = Double(AVSpeechUtteranceDefaultSpeechRate)
    @AppStorage("nav.audio.duck") private var duckOtherAudio = true
    @State private var voices: [NavigationVoiceCatalog.Option] = []
    @State private var hasHighQualityVoice = true
    @State private var personalVoiceStatus = NavigationVoiceCatalog.personalVoiceStatus()
    @State private var requestingPersonalVoice = false
    @Environment(\.scenePhase) private var phase
    let onPreview: () -> Void

    private var mode: VoiceGuidanceMode {
        VoiceGuidanceMode(rawValue: modeRaw) ?? .full
    }

    private func refreshVoices() {
        voices = NavigationVoiceCatalog.availableOptions()
        hasHighQualityVoice = NavigationVoiceCatalog.hasHighQualityVoice()
        personalVoiceStatus = NavigationVoiceCatalog.personalVoiceStatus()
    }

    private var personalVoiceSummary: String {
        switch personalVoiceStatus {
        case .authorized:
            let hasVoice = voices.contains { $0.isPersonalVoice }
            return hasVoice ? "Ready to use" : "Create one in iOS Settings → Accessibility"
        case .denied:
            return "Turned off in iOS Settings"
        case .unsupported:
            return "Not available on this iPhone"
        case .notDetermined:
            return "Use your own iOS Personal Voice"
        @unknown default:
            return "Use your own iOS Personal Voice"
        }
    }

    private var selectedVoiceLabel: String {
        if voiceID.isEmpty { return "Best available" }
        if let match = voices.first(where: { $0.id == voiceID }) {
            return match.name.contains(match.qualityLabel) ? match.name : "\(match.name) · \(match.qualityLabel)"
        }
        return "Best available"
    }

    var body: some View {
        SettingsSection("Voice", footer: footer) {
            SettingsChoice {
                Picker("Voice guidance", selection: $modeRaw) {
                    ForEach(VoiceGuidanceMode.allCases, id: \.rawValue) { item in
                        Text(item.label).tag(item.rawValue)
                    }
                }
            }
            if mode != .muted {
                if !voices.isEmpty {
                    NavigationLink {
                        NavigationVoicePickerView(voices: voices, selectedVoiceID: $voiceID, onRefresh: refreshVoices)
                    } label: {
                        SettingsRow("person.wave.2", "Voice", subtitle: selectedVoiceLabel) {
                            Image(systemName: "chevron.right")
                                .font(SettingsStyle.detail).foregroundStyle(P.textTertiary)
                        }
                        .contentShape(Rectangle())
                    }
                }
                VStack(alignment: .leading, spacing: S.xs) {
                    Text("Speaking speed").font(SettingsStyle.title)
                    Slider(value: $speechRate, in: 0.38...0.62, step: 0.02) {
                        Text("Speaking speed")
                    } minimumValueLabel: {
                        Image(systemName: "tortoise").foregroundStyle(P.textSecondary)
                    } maximumValueLabel: {
                        Image(systemName: "hare").foregroundStyle(P.textSecondary)
                    }
                    .tint(P.powerDrawAccent)
                }
                SettingsToggle(icon: "music.note", title: "Lower music", subtitle: "While directions play",
                               isOn: $duckOtherAudio)
                if personalVoiceStatus == .notDetermined {
                    SettingsAction(icon: "waveform.and.mic",
                                   title: requestingPersonalVoice ? "Asking…" : "Use my Personal Voice",
                                   chevron: false) { enablePersonalVoice() }
                        .disabled(requestingPersonalVoice)
                } else {
                    SettingsRow("waveform.and.mic", "Personal Voice", subtitle: personalVoiceSummary) { EmptyView() }
                }
                SettingsAction(icon: "play.circle", title: "Test voice", tint: P.powerDrawAccent,
                               chevron: false) { onPreview() }
            }
        }
        .onAppear {
            if voices.isEmpty { refreshVoices() }
        }
        .onChange(of: phase) { _, value in
            // Voices downloaded in iOS Settings appear on return.
            if value == .active { refreshVoices() }
        }
    }

    private var footer: String? {
        if mode == .muted { return "Directions stay on screen without sound." }
        if !hasHighQualityVoice {
            return "Only basic voices are installed. For a natural one, download a Premium voice in iOS Settings → Accessibility → Spoken Content → Voices. It’s free and works offline."
        }
        return nil
    }

    private func enablePersonalVoice() {
        requestingPersonalVoice = true
        Task {
            personalVoiceStatus = await NavigationVoiceCatalog.requestPersonalVoiceAuthorization()
            requestingPersonalVoice = false
            refreshVoices()
        }
    }
}

private struct NavigationVoicePickerView: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography

    let voices: [NavigationVoiceCatalog.Option]
    @Binding var selectedVoiceID: String
    let onRefresh: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var highQualityVoices: [NavigationVoiceCatalog.Option] {
        voices.filter { $0.isPersonalVoice || $0.isSiri || $0.qualityLabel.contains("Premium") || $0.qualityLabel.contains("Enhanced") }
    }

    private var standardVoices: [NavigationVoiceCatalog.Option] {
        voices.filter { !($0.isPersonalVoice || $0.isSiri || $0.qualityLabel.contains("Premium") || $0.qualityLabel.contains("Enhanced")) }
    }

    var body: some View {
        List {
            Section {
                voiceRow(id: "", title: "Best available", subtitle: "Automatically picks Personal Voice, Premium, or Enhanced")
            }
            if !highQualityVoices.isEmpty {
                Section("Recommended") {
                    ForEach(highQualityVoices) { option in
                        voiceRow(id: option.id, title: option.name, subtitle: option.qualityLabel)
                    }
                }
            }
            if !standardVoices.isEmpty {
                Section("Standard") {
                    ForEach(standardVoices) { option in
                        voiceRow(id: option.id, title: option.name, subtitle: option.qualityLabel)
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(P.canvas.ignoresSafeArea())
        .navigationTitle("Navigation Voice")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { onRefresh() }
    }

    private func voiceRow(id: String, title: String, subtitle: String) -> some View {
        Button {
            selectedVoiceID = id
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(F.detail)
                        .foregroundStyle(P.textPrimary)
                    Text(subtitle)
                        .font(F.pill)
                        .foregroundStyle(P.textSecondary)
                }
                Spacer()
                if selectedVoiceID == id {
                    Image(systemName: "checkmark")
                        .foregroundStyle(P.regen)
                }
            }
            .contentShape(Rectangle())
        }
        .listRowBackground(P.surface1)
    }
}
