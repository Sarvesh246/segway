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
    @Environment(\.openURL) private var openURL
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
        .tint(P.powerDraw).buttonStyle(.plain)
        .background(P.canvas.ignoresSafeArea())
        .obsidianSheetChrome()
        .animation(DesignSystem.Motion.snappy, value: session.waiting)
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
                            Text("Ask about remaining range, places to eat, today's schedule, or where you parked.")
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
                        row(entry).id(entry.id)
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

    private func row(_ entry: CopilotEntry) -> some View {
        let message = entry.message
        return VStack(alignment: .leading, spacing: S.sm) {
            Rectangle().fill(P.hairline).frame(height: M.hairlineWidth)
            Text(message.role == .rider ? "You" : "Copilot").font(F.pill).foregroundStyle(P.textSecondary)
            if let source = entry.scooterSource, source.shouldDisplayPill {
                Text("Scooter").font(F.pill).provenancePill(for: source)
            }
            if let source = entry.contextSource, source.shouldDisplayPill { ProvenancePill(source: source) }
            if message.role == .assistant {
                CopilotMessageText(text: message.text)
            } else {
                Text(message.text).fixedSize(horizontal: false, vertical: true)
            }
            if let action = entry.action { actionButtons(action, entry: entry) }
            if let spot = entry.parking, spot.coordinate.isValid {
                RideMap(
                    camera: .init(target: spot.coordinate, tilt: 0),
                    layers: .init(racks: [.init(title: spot.title, coordinate: spot.coordinate)]), interactive: false
                )
                .allowsHitTesting(false).frame(height: DesignSystem.Dashboard.heroHeight)
                .clipShape(RoundedRectangle(cornerRadius: M.controlRadius))
                Button("Walk back in Apple Maps") { ride.send?(.walkBack(spot)) }
                    .gloveTapTarget().disabled(ride.data.moving)
                TelemetryReadout(reading: spot.parkedAt, font: F.detail) {
                    Text($0.formatted(date: .abbreviated, time: .shortened))
                }
            }
            if message.role == .assistant, let card = message.itinerary {
                CopilotItineraryCard(card: card, details: entry.details,
                    canStart: ride.planning.start != nil && entry.details != nil, accepted: ride.data.departure == card) { action in
                    guard session.perform(action, entry: entry, ride: ride) else { return }
                    if action == .start { dismiss(); onStart?() }
                }
            }
        }
    }

    @ViewBuilder
    private func actionButtons(_ action: CopilotAction, entry: CopilotEntry) -> some View {
        HStack(spacing: S.sm) {
            switch action {
            case .wakeScooter:
                pill("Turn on scooter", icon: "power", tint: P.regen) {
                    session.resolve(entry, approved: true, ride: ride)
                }
                pill("Not now", icon: "xmark", tint: P.textSecondary) {
                    session.resolve(entry, approved: false, ride: ride)
                }
            case .openLocationSettings:
                pill("Open location settings", icon: "location", tint: P.powerDraw) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
        }
        .disabled(session.waiting || ride.data.moving)
    }

    private func pill(_ title: String, icon: String, tint: Color, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            Label(title, systemImage: icon)
                .padding(.horizontal, S.lg).gloveTapTarget()
                .foregroundStyle(tint)
                .background(P.surface1, in: M.capsule)
                .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
        }
    }

    private var chips: some View {
        ForEach(CopilotSession.prompts, id: \.self) { prompt in
            Button { submit(prompt) } label: {
                Label(prompt, systemImage: promptIcon(prompt))
                    .multilineTextAlignment(.leading).padding(.horizontal, S.lg)
                    .gloveTapTarget().background(P.surface1, in: M.capsule)
                    .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
            }
        }.disabled(session.waiting)
    }

    private func promptIcon(_ prompt: String) -> String {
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
