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
    @FocusState private var typing: Bool
    @State private var draft = ""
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
        // Closing the sheet ends the session; the next one starts clean.
        .onDisappear { session.reset() }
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
                        Text("Try asking").font(F.pill).foregroundStyle(P.textSecondary)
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
        ForEach(CopilotSession.actionPrompts + CopilotSession.prompts, id: \.self) { prompt in
            Button { submit(prompt) } label: {
                Label(prompt, systemImage: promptIcon(prompt))
                    .multilineTextAlignment(.leading).padding(.horizontal, S.lg)
                    .gloveTapTarget().background(P.surface1, in: M.capsule)
                    .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
            }
        }.disabled(session.waiting)
    }

    private func promptIcon(_ prompt: String) -> String {
        if prompt.contains("report") { return "list.bullet.rectangle" }
        if prompt.contains("Lock") { return "lock.fill" }
        if prompt.contains("Navigate") { return "map.fill" }
        if prompt.contains("eat") { return "fork.knife" }
        if prompt.contains("class") { return "calendar" }
        if prompt.contains("park") { return "parkingsign.circle" }
        return "list.bullet.clipboard"
    }

    private var composer: some View {
        VStack(spacing: S.sm) {
            if !typing && !session.entries.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: S.sm) { chips }
                }
            }
            HStack(spacing: S.xs) {
                TextField("Ask Copilot", text: $draft)
                    .gloveTapTarget().focused($typing).submitLabel(.send).onSubmit { submit(draft) }
                    .padding(.leading, S.lg)
                Button { submit(draft) } label: {
                    Image(systemName: "arrow.up").gloveTapTarget()
                }
                .accessibilityLabel("Send")
                .disabled(session.waiting || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.background(P.surface1, in: RoundedRectangle(cornerRadius: M.controlRadius))
        }
    }

    private func submit(_ text: String) {
        guard !ride.data.moving, !session.waiting else { return }
        typing = false
        session.ask(text, ride: ride)
        if text == draft { draft = "" }
    }
}
