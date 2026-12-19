import SwiftUI

/// Renders whichever structured result a reply carries.
struct CopilotCardView: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics

    let attachment: CopilotAttachment
    let busy: Bool
    let showPlace: (CopilotPlace) -> Void
    let confirm: (UUID) -> Void

    var body: some View {
        switch attachment.card {
        case .report(let report): CopilotReportCard(report: report)
        case .places(let places): placeList(places)
        case .rides(let rides): rideList(rides)
        case .status(let command, let result): status(command, result)
        case .confirm(let command): proposal(command)
        }
    }

    private func status(_ command: CopilotCommand, _ result: CopilotCommandResult) -> some View {
        HStack(spacing: S.md) {
            badge(result.success ? command.icon : "exclamationmark", result.success ? P.regen : P.caution)
            VStack(alignment: .leading, spacing: S.xs) {
                Text(command.title).font(F.detail.bold())
                Text(result.message).font(F.pill).foregroundStyle(P.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if result.success {
                Image(systemName: "checkmark").font(F.pill).foregroundStyle(P.regen).accessibilityHidden(true)
            }
        }
        .padding(S.md)
        .cardSurface(M.cardRadius)
        .accessibilityElement(children: .combine)
    }

    private func proposal(_ command: CopilotCommand) -> some View {
        Button { confirm(attachment.id) } label: {
            HStack(spacing: S.md) {
                badge(command.icon, P.powerDrawAccent)
                Text(command.title).font(F.detail.bold())
                Spacer(minLength: 0)
                Text("Confirm").font(F.pill)
                    .foregroundStyle(P.canvas)
                    .padding(.horizontal, S.md).padding(.vertical, S.sm)
                    .background(P.powerDraw, in: M.capsule)
            }
            .padding(S.md)
            .cardSurface(M.cardRadius)
        }
        .disabled(busy)
    }

    private func badge(_ icon: String, _ tint: Color) -> some View {
        Image(systemName: icon).font(F.reading).foregroundStyle(tint)
            .frame(width: S.xxl + S.sm, height: S.xxl + S.sm)
            .background(P.surface2, in: Circle())
    }

    private func placeList(_ places: [CopilotPlace]) -> some View {
        VStack(spacing: S.sm) {
            ForEach(places) { place in
                Button { showPlace(place) } label: {
                    HStack(spacing: S.md) {
                        badge("mappin", P.powerDrawAccent)
                        VStack(alignment: .leading, spacing: S.xs) {
                            Text(place.title).font(F.detail.bold()).multilineTextAlignment(.leading)
                            HStack(spacing: S.sm) {
                                if let distance = place.distance { Text(distance) }
                                if place.reachable == false {
                                    Text("Beyond range").foregroundStyle(P.caution)
                                }
                            }
                            .font(F.pill).foregroundStyle(P.textSecondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "arrow.up.right").foregroundStyle(P.powerDrawAccent)
                    }
                    .padding(S.md)
                    .cardSurface(M.cardRadius)
                }
                .accessibilityHint("Shows the route on the map")
            }
        }
    }

    private func rideList(_ rides: [CopilotRideRow]) -> some View {
        VStack(alignment: .leading, spacing: S.md) {
            ForEach(rides) { ride in
                HStack {
                    VStack(alignment: .leading, spacing: S.xs) {
                        Text(ride.date.formatted(date: .abbreviated, time: .omitted)).font(F.detail.bold())
                        Text(ride.date.formatted(date: .omitted, time: .shortened))
                            .font(F.pill).foregroundStyle(P.textSecondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: S.xs) {
                        Text(ride.distance).font(F.reading)
                        if let minutes = ride.minutes {
                            Text("\(minutes) min").font(F.pill).foregroundStyle(P.textSecondary)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .cockpitCard()
    }
}
