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
            return hasVoice ? "Personal Voice ready" : "Allowed — create one in iOS Settings"
        case .denied:
            return "Personal Voice denied in iOS Settings"
        case .unsupported:
            return "Personal Voice unavailable on this device"
        case .notDetermined:
            return "Use your own iOS Personal Voice"
        @unknown default:
            return "Use your own iOS Personal Voice"
        }
    }

    private var selectedVoiceLabel: String {
        if voiceID.isEmpty { return "Best available" }
        if let match = voices.first(where: { $0.id == voiceID }) {
            return "\(match.name) (\(match.qualityLabel))"
        }
        return "Best available"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: S.md) {
            Label("Spoken Navigation", systemImage: mode.icon).font(F.reading)
            Picker("Voice guidance", selection: $modeRaw) {
                ForEach(VoiceGuidanceMode.allCases, id: \.rawValue) { item in
                    Text(item.label).tag(item.rawValue)
                }
            }
            .pickerStyle(.segmented)

            if mode != .muted {
                Toggle("Lower music during directions", isOn: $duckOtherAudio).tint(P.regen)
                if !voices.isEmpty {
                    NavigationLink {
                        NavigationVoicePickerView(
                            voices: voices,
                            selectedVoiceID: $voiceID,
                            onRefresh: refreshVoices
                        )
                    } label: {
                        HStack {
                            Text("Voice")
                                .foregroundStyle(P.textPrimary)
                            Spacer()
                            Text(selectedVoiceLabel)
                                .foregroundStyle(P.textSecondary)
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(F.pill)
                                .foregroundStyle(P.textTertiary)
                        }
                        .gloveTapTarget()
                        .padding(.horizontal, S.md)
                        .background(P.surface2.opacity(0.6), in: RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous))
                    }
                }
                if !hasHighQualityVoice {
                    Label(
                        "Only robotic Standard voices are installed. Download a Premium voice (like Ava or Zoe) in iOS Settings → Accessibility → Spoken Content → Voices for free, unlimited offline speech.",
                        systemImage: "waveform.badge.exclamationmark"
                    )
                    .font(F.pill)
                    .foregroundStyle(P.caution)
                }
                VStack(alignment: .leading, spacing: S.xs) {
                    Text("Speech speed").font(F.pill).foregroundStyle(P.textSecondary)
                    Slider(value: $speechRate, in: 0.38...0.62, step: 0.02)
                        .tint(P.powerDrawAccent)
                }
                HStack {
                    Label(personalVoiceSummary, systemImage: "person.wave.2")
                        .font(F.pill)
                        .foregroundStyle(personalVoiceStatus == .authorized ? P.regen : P.textSecondary)
                    Spacer()
                    if personalVoiceStatus == .notDetermined {
                        Button(requestingPersonalVoice ? "Asking…" : "Enable") {
                            requestingPersonalVoice = true
                            Task {
                                let status = await NavigationVoiceCatalog.requestPersonalVoiceAuthorization()
                                personalVoiceStatus = status
                                requestingPersonalVoice = false
                                refreshVoices()
                            }
                        }
                        .font(F.pill)
                        .foregroundStyle(P.powerDrawAccent)
                        .disabled(requestingPersonalVoice)
                    }
                }
                Button {
                    onPreview()
                } label: {
                    Label("Test voice", systemImage: "play.circle")
                        .frame(maxWidth: .infinity).gloveTapTarget()
                        .foregroundStyle(P.powerDrawAccent)
                        .background(P.surface2, in: M.capsule)
                }
                Text("Best free unlimited option: on-device Premium voices or Personal Voice (no API limits, works offline). Street abbreviations like Dr and Ave are expanded automatically when spoken.")
                    .font(F.pill).foregroundStyle(P.textSecondary)
            }
        }
        .cockpitCard()
        .onAppear {
            if voices.isEmpty { refreshVoices() }
        }
        .onChange(of: phase) { _, value in
            // Voices downloaded in iOS Settings appear on return.
            if value == .active { refreshVoices() }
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
