import SwiftUI
import Observation

struct CopilotSheetView: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics
    let ride: CockpitRide
    var onStart: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @FocusState private var typing: Bool
    @State private var draft = ""
    @State private var suggestions: [CopilotSuggestion] = []
    @State private var here: GeoCoordinate?
    @State private var voice = VoiceCopilotEngine()
    private var session: CopilotSession { ride.copilot }

    var body: some View {
        VStack(spacing: S.sm) {
            HStack(spacing: S.sm) {
                Image(systemName: "waveform")
                Text("Copilot").font(F.reading)
                Spacer()
                if !session.entries.isEmpty {
                    Button { session.reset() } label: { Image(systemName: "square.and.pencil").gloveTapTarget() }
                        .accessibilityLabel("New chat")
                }
                Button {
                    voice.spokenReadbackEnabled.toggle()
                    if !voice.spokenReadbackEnabled { voice.stopSpeaking() }
                } label: {
                    Image(systemName: voice.spokenReadbackEnabled ? "speaker.wave.2.fill" : "speaker.slash")
                        .gloveTapTarget()
                }
                .accessibilityLabel(voice.spokenReadbackEnabled ? "Mute voice readback" : "Enable voice readback")
                Button { dismiss() } label: { Image(systemName: "xmark").gloveTapTarget() }
                    .accessibilityLabel("Close Copilot")
            }
            if ride.data.moving {
                Spacer()
                Label("Park to use Copilot", systemImage: "lock.fill")
                Spacer()
            } else {
                transcript.safeAreaInset(edge: .bottom, spacing: S.sm) {
                    composer.background(P.canvas)
                }
                if let error = session.actionError {
                    Text(error).font(F.pill).foregroundStyle(P.caution)
                }
            }
        }
        .padding(.horizontal, S.lg).padding(.bottom, S.sm)
        .font(F.detail).monospacedDigit().foregroundStyle(P.textPrimary)
        .tint(P.powerDraw).buttonStyle(.cockpitPress)
        .background(P.canvas.ignoresSafeArea())
        .obsidianSheetChrome()
        .animation(DesignSystem.Motion.arrive, value: session.entries.count)
        .animation(DesignSystem.Motion.snappy, value: session.waiting)
        .sensoryFeedback(DesignSystem.Haptics.confirmation, trigger: session.entries.count) { old, new in
            new > old && session.entries.last?.message.role == .assistant
        }
        .onChange(of: ride.sheetDismissals) { dismiss() }
        .onChange(of: ride.data.moving, initial: true) { _, moving in
            if moving { typing = false; dismiss() }
        }
        .onChange(of: session.entries.count, initial: true) {
            refresh()
            if let last = session.entries.last, last.message.role == .assistant {
                voice.speakIfEnabled(last.message.text)
            }
        }
        .onChange(of: voice.transcript) { _, text in
            if voice.isListening, !text.isEmpty { draft = text }
        }
        .task { await locate() }
        // Closing the sheet ends the session; the next one starts clean.
        .onDisappear {
            voice.stopListening()
            voice.stopSpeaking()
            session.reset()
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: S.lg) {
                    if session.entries.isEmpty {
                        VStack(alignment: .leading, spacing: S.sm) {
                            Text("Your riding assistant").font(F.reading)
                            Text("Ask for a full report, lock or power your scooter, navigate anywhere, or plan your day.")
                                .foregroundStyle(P.textSecondary)
                            if let soc = ride.data.telemetry.stateOfChargePercent.live, ride.data.connected {
                                Label("\(soc, format: .number.precision(.fractionLength(0)))% live · \(ride.data.telemetry.modeLabel.live ?? "Mode unavailable")",
                                      systemImage: "scooter")
                                    .font(F.pill).foregroundStyle(P.regen)
                                    .padding(.horizontal, S.sm).padding(.vertical, S.xs)
                                    .background(P.surface2, in: M.capsule)
                            }
                        }
                        .padding(S.md)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(P.surface1, in: RoundedRectangle(cornerRadius: M.cardRadius))
                        .overlay(RoundedRectangle(cornerRadius: M.cardRadius).strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
                        Text("Suggested for now").font(F.pill).foregroundStyle(P.textSecondary)
                        VStack(alignment: .leading, spacing: S.sm) { chips }
                    }
                    ForEach(session.entries) { entry in
                        CopilotEntryRow(entry: entry, ride: ride, onStart: onStart)
                            .id(entry.id)
                            .transition(reduceMotion ? .opacity : .asymmetric(
                                insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity))
                    }
                    if session.waiting {
                        CopilotThinkingPill()
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: session.entries.last?.id) { _, id in
                if let id { proxy.scrollTo(id, anchor: .top) }
            }
        }
    }

    private var chips: some View {
        ForEach(suggestions) { suggestion in
            Button { submit(suggestion.text) } label: {
                Label(suggestion.text, systemImage: suggestion.icon)
                    .multilineTextAlignment(.leading).padding(.horizontal, S.lg)
                    .gloveTapTarget().background(P.surface1, in: M.capsule)
                    .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
            }
        }.disabled(session.waiting)
    }

    private var nextChips: some View {
        ForEach(suggestions.prefix(CopilotSuggestionEngine.followUpCount)) { suggestion in
            Button { submit(suggestion.text) } label: {
                Text(suggestion.text)
                    .font(F.pill).multilineTextAlignment(.center)
                    .lineLimit(2).minimumScaleFactor(0.85)
                    .padding(.horizontal, S.sm).padding(.vertical, S.xs)
                    .frame(maxWidth: .infinity, minHeight: S.xxl + S.md, maxHeight: .infinity)
                    .background(P.surface1, in: M.capsule)
                    .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
                    .contentShape(M.capsule)
            }
        }.disabled(session.waiting)
    }

    private func refresh() {
        suggestions = session.suggestions(ride: ride, here: here)
    }

    /// Where the rider is changes what they're likely to want.
    private func locate() async {
        // Only for the running app, which is when habits are being learned.
        guard let habits = session.habits else { return }
        var fix = ride.riderPosition
        if fix == nil { fix = try? await TripLocation().origin() }
        guard let fix, !Task.isCancelled else { return }
        habits.observe(fix)
        here = fix
        refresh()
    }

    private var composer: some View {
        VStack(spacing: S.sm) {
            if !typing && !session.entries.isEmpty {
                // Side by side and equal, so all three are visible without scrolling.
                let row = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: S.xs)) : AnyLayout(HStackLayout(spacing: S.xs))
                row { nextChips }.fixedSize(horizontal: false, vertical: true)
            }
            let canSend = !session.waiting && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            HStack(spacing: S.xs) {
                Button {
                    voice.toggleListening { spoken in
                        draft = spoken
                        submit(spoken)
                    }
                } label: {
                    Image(systemName: voice.isListening ? "mic.fill" : "mic")
                        .foregroundStyle(voice.isListening ? P.critical : P.textPrimary)
                        .gloveTapTarget()
                }
                .accessibilityLabel(voice.isListening ? "Stop listening" : "Voice Copilot")
                .disabled(session.waiting)
                TextField(voice.isListening ? "Listening…" : "Ask Copilot", text: $draft)
                    .gloveTapTarget().focused($typing).submitLabel(.send).onSubmit { submit(draft) }
                Button { submit(draft) } label: {
                    Image(systemName: "arrow.up")
                        .font(F.detail.bold())
                        .foregroundStyle(canSend ? P.canvas : P.textTertiary)
                        .frame(width: 36, height: 36)
                        .background(canSend ? P.powerDraw : P.surface2, in: Circle())
                        .gloveTapTarget()
                }
                .accessibilityLabel("Send")
                .disabled(!canSend)
            }
            .padding(.trailing, S.xs)
            .cardSurface(M.controlRadius)
            if let voiceErr = voice.errorMessage {
                Text(voiceErr).font(F.pill).foregroundStyle(P.caution)
            }
        }
    }

    private func submit(_ text: String) {
        guard !ride.data.moving, !session.waiting else { return }
        typing = false
        session.ask(text, ride: ride)
        if text == draft { draft = "" }
    }
}
