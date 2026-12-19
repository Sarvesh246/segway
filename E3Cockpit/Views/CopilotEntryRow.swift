import SwiftUI

/// One turn: the rider's words on the right, Copilot's reply and its cards on the left.
struct CopilotEntryRow: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics

    let entry: CopilotEntry
    let ride: CockpitRide
    var onStart: (() -> Void)?
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    private var session: CopilotSession { ride.copilot }
    private var message: CopilotMessage { entry.message }

    var body: some View {
        if message.role == .rider {
            Text(message.text)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, S.lg).padding(.vertical, S.md)
                .foregroundStyle(P.canvas)
                .background(P.powerDraw, in: bubble(tail: .bottomTrailing))
                .padding(.leading, S.xxl)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityLabel("You: \(message.text)")
        } else {
            reply.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func bubble(tail: UnitPoint) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: M.cardRadius,
            bottomLeadingRadius: tail == .bottomLeading ? S.xs : M.cardRadius,
            bottomTrailingRadius: tail == .bottomTrailing ? S.xs : M.cardRadius,
            topTrailingRadius: M.cardRadius, style: .continuous
        )
    }

    private var reply: some View {
        VStack(alignment: .leading, spacing: S.sm) {
            if !message.text.isEmpty {
                CopilotMessageText(text: message.text)
                    .padding(.horizontal, S.lg).padding(.vertical, S.md)
                    .background(P.surface1, in: bubble(tail: .bottomLeading))
                    .overlay(bubble(tail: .bottomLeading).stroke(P.hairline, lineWidth: M.hairlineWidth))
                    .padding(.trailing, S.xl)
            }
            if let source = entry.scooterSource, source.shouldDisplayPill, entry.cards.isEmpty {
                Text("Scooter").font(F.pill).provenancePill(for: source)
            }
            if let source = entry.contextSource, source.shouldDisplayPill { ProvenancePill(source: source) }
            ForEach(entry.cards) { attachment in
                CopilotCardView(
                    attachment: attachment, busy: session.waiting,
                    showPlace: { place in
                        ride.agent?.show(place: StopNode(title: place.title, coordinate: place.coordinate))
                    },
                    confirm: { session.confirm($0, in: entry.id, ride: ride) }
                )
            }
            if let action = entry.action { actionButtons(action) }
            if let spot = entry.parking, spot.coordinate.isValid { parking(spot) }
            if let card = message.itinerary {
                CopilotItineraryCard(card: card, details: entry.details,
                    canStart: ride.planning.start != nil && entry.details != nil,
                    accepted: ride.data.departure == card) { action in
                    guard session.perform(action, entry: entry, ride: ride) else { return }
                    if action == .start { dismiss(); onStart?() }
                }
            }
        }
    }

    @ViewBuilder private func parking(_ spot: ParkedCardItem) -> some View {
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

    private func actionButtons(_ action: CopilotAction) -> some View {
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
}
