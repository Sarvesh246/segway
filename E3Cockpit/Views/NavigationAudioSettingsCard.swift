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
    @Environment(\.scenePhase) private var phase
    let onPreview: () -> Void

    private var mode: VoiceGuidanceMode {
        VoiceGuidanceMode(rawValue: modeRaw) ?? .full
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
                    Picker("Voice", selection: $voiceID) {
                        Text("Best available").tag("")
                        ForEach(voices) { option in
                            Text("\(option.name) (\(option.qualityLabel))").tag(option.id)
                        }
                    }
                    .pickerStyle(.menu)
                }
                VStack(alignment: .leading, spacing: S.xs) {
                    Text("Speech speed").font(F.pill).foregroundStyle(P.textSecondary)
                    Slider(value: $speechRate, in: 0.38...0.62, step: 0.02)
                        .tint(P.powerDrawAccent)
                }
                Button {
                    onPreview()
                } label: {
                    Label("Test voice", systemImage: "play.circle")
                        .frame(maxWidth: .infinity).gloveTapTarget()
                        .foregroundStyle(P.powerDrawAccent)
                        .background(P.surface2, in: M.capsule)
                }
                Text("Download Enhanced or Siri voices in iOS Settings → Accessibility → Spoken Content → Voices.")
                    .font(F.pill).foregroundStyle(P.textSecondary)
            }
        }
        .cockpitCard()
        .onAppear {
            if voices.isEmpty { voices = NavigationVoiceCatalog.availableOptions() }
        }
        .onChange(of: phase) { _, value in
            // Voices downloaded in iOS Settings appear on return.
            if value == .active { voices = NavigationVoiceCatalog.availableOptions() }
        }
    }
}
