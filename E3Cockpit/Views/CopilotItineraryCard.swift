import SwiftUI

/// Additional outputs supplied by the routing and scheduling engines for the first visit.
struct CopilotTripDetails: Sendable {
    let rackName: String
    let rack: GeoCoordinate
    let outboundRide, outboundWalk, returnRide, returnWalk: ProvenancedValue<TimeInterval>
    let dwell: ProvenancedValue<TimeInterval>
    let returnCharge, reserve: ProvenancedValue<Double>
    let latestDeparture: ProvenancedValue<Date>
}

struct CopilotItineraryCard: View {
    enum Action { case start, accept, decline }
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics
    let card: ProposedItineraryCard
    let details: CopilotTripDetails?
    let canStart: Bool
    let accepted: Bool
    let perform: (Action) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("home.motion") private var motion = true
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: S.md) {
            Text(card.title).font(F.reading)
            if let visit = card.plan.visits.first {
                destination(visit.stop)
                if let details {
                    pair("Outbound", minutes(details.outboundRide, "ride"), minutes(details.outboundWalk, "walk"))
                    pair("Return", minutes(details.returnWalk, "walk"), minutes(details.returnRide, "ride"))
                    reading("At venue", minutes(details.dwell))
                } else {
                    Text("Rack and travel times unavailable").foregroundStyle(P.textSecondary)
                }
                rule
                reading("Battery on arrival", percent(visit.remainingSoCPercent))
                reading("Battery back home", percent(details?.returnCharge ?? .unavailable(reason: "No return leg")))
                rule
                reading("Leave at", clock(card.plan.departure))
                reading("Latest leave-by", clock(details?.latestDeparture ?? .unavailable(reason: "No deadline")))
                ForEach(Array(card.plan.visits.dropFirst())) { next in
                    reading(next.stop.title, clock(next.arrival))
                }
                explanation(visit)
                if card.feasibility.status != .feasible {
                    Text(card.feasibility.status == .infeasible ? "Plan exceeds trip limits" : "Feasibility unknown")
                        .foregroundStyle(P.caution)
                }
                actions.disabled(card.feasibility.status == .infeasible)
                if !canStart {
                    Text("Route guidance unavailable").font(F.pill).foregroundStyle(P.textSecondary)
                }
            } else {
                Text("No destination available")
            }
            if !accepted {
                Button { perform(.decline) } label: {
                    Text("Not Interested").frame(maxWidth: .infinity).gloveTapTarget()
                        .foregroundStyle(P.textSecondary)
                }
            }
        }.font(F.detail).monospacedDigit().buttonStyle(.cockpitPress).foregroundStyle(P.textPrimary).cockpitCard()
    }

    private var rule: some View {
        Rectangle().fill(P.hairline).frame(height: M.hairlineWidth)
    }

    @ViewBuilder private func destination(_ stop: StopNode) -> some View {
        if stop.coordinate.isValid {
            RideMap(
                camera: .init(target: stop.coordinate, zoom: DesignSystem.MapStyle.zoom, tilt: 0),
                layers: .init(racks: pins(for: stop)), interactive: false, fitPins: true
            )
            .allowsHitTesting(false).frame(height: DesignSystem.Dashboard.heroHeight)
            .clipShape(RoundedRectangle(cornerRadius: M.controlRadius))
        }
        Label(stop.title, systemImage: "mappin")
        if let details {
            Label(details.rackName, systemImage: "bicycle").foregroundStyle(P.textSecondary)
        }
    }

    private func pins(for stop: StopNode) -> [GoogleMapBridgeView.Rack] {
        var pins = [GoogleMapBridgeView.Rack(title: stop.title, coordinate: stop.coordinate, isRack: false)]
        if let details, details.rack.isValid {
            pins.append(.init(title: details.rackName, coordinate: details.rack))
        }
        return pins
    }

    private func explanation(_ visit: MultiStopPlan.Visit) -> some View {
        VStack(alignment: .leading, spacing: S.sm) {
            Button {
                withAnimation(motion && !reduceMotion ? DesignSystem.Motion.disclosure : nil) { expanded.toggle() }
            } label: {
                Label("Why?", systemImage: expanded ? "chevron.up" : "chevron.down")
                    .gloveTapTarget().foregroundStyle(P.textSecondary)
            }.accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded {
                reading("Venue arrival", clock(visit.arrival))
                reading("Venue departure", clock(visit.departure))
                reading("Trip energy", card.plan.totalEnergyWh.map {
                    $0.formatted(.number.precision(.fractionLength(0))) + " Wh"
                })
                reading("Lowest battery", percent(card.feasibility.minimumSoCPercent))
                if let details { reading("Reserve", percent(details.reserve)) }
                ForEach(card.feasibility.relaxationProposals) { proposal in
                    Text(proposal.reason)
                }
            }
        }
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: S.sm) { buttons }
            VStack(spacing: S.sm) { buttons }
        }
    }

    @ViewBuilder private var buttons: some View {
        Button { perform(.start) } label: {
            Text("Start Route").padding(.horizontal, S.sm).frame(maxWidth: .infinity).gloveTapTarget()
                .foregroundStyle(canStart ? P.canvas : P.textSecondary)
                .background(canStart ? P.powerDraw : P.surface2, in: M.capsule)
        }.disabled(!canStart)
        Button { perform(.accept) } label: {
            Text(accepted ? "Accepted" : "Accept Plan").padding(.horizontal, S.sm)
                .frame(maxWidth: .infinity).gloveTapTarget().background(P.surface2, in: M.capsule)
        }.disabled(accepted)
    }

    @ViewBuilder private func pair(_ title: String, _ a: ProvenancedValue<String>, _ b: ProvenancedValue<String>) -> some View {
        if a.provenance == b.provenance, let second = b.value {
            reading(title, a.map { $0 + " · " + second })
        } else {
            VStack(alignment: .leading, spacing: S.xs) {
                Text(title).foregroundStyle(P.textSecondary)
                TelemetryReadout(reading: a, font: F.detail) { Text($0) }
                TelemetryReadout(reading: b, font: F.detail) { Text($0) }
            }
        }
    }

    private func reading(_ title: String, _ value: ProvenancedValue<String>) -> some View {
        let label = Text(title).font(F.pill).foregroundStyle(P.textSecondary)
        let number = TelemetryReadout(reading: value, font: F.detail) { Text($0) }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: S.sm) { label; Spacer(minLength: S.xs); number }
            VStack(alignment: .leading, spacing: S.xs) { label; number }
        }.accessibilityElement(children: .combine)
    }

    private func minutes(_ value: ProvenancedValue<TimeInterval>, _ suffix: String = "") -> ProvenancedValue<String> {
        value.map { ($0 / 60).formatted(.number.precision(.fractionLength(0...1))) + " min" +
            (suffix.isEmpty ? "" : " " + suffix) }
    }

    private func percent(_ value: ProvenancedValue<Double>) -> ProvenancedValue<String> {
        value.map { $0.formatted(.number.precision(.fractionLength(0...1))) + "%" }
    }

    private func clock(_ value: ProvenancedValue<Date>) -> ProvenancedValue<String> {
        value.map { $0.formatted(date: Calendar.current.isDateInToday($0) ? .omitted : .abbreviated, time: .shortened) }
    }
}

#if DEBUG
@MainActor private func dinnerPreview() -> CockpitRide {
    func estimate<T: Sendable>(_ value: T) -> ProvenancedValue<T> {
        .estimated(value, confidence: 0.8, sampleCount: 3)
    }
    let ride = CockpitRide()
    let deadline = Calendar.current.date(bySettingHour: 19, minute: 0, second: 0, of: .now) ?? .now
    let hall = GeoCoordinate(latitude: 30.6172, longitude: -96.3479)
    let food = StopNode(title: "Northgate Tacos", coordinate: .init(latitude: 30.6199, longitude: -96.3461),
                        dwellDuration: 1_500, preferredRackID: "preview-rack")
    let home = StopNode(title: "Hullabaloo Hall", coordinate: hall, timing: .fixedDeadline(deadline))
    let plan = MultiStopPlan(origin: hall, visits: [
        .init(stop: food, arrival: estimate(deadline.addingTimeInterval(-2_340)),
              departure: estimate(deadline.addingTimeInterval(-840)),
              remainingSoCPercent: estimate(42), rackID: food.preferredRackID),
        .init(stop: home, arrival: estimate(deadline.addingTimeInterval(-300)),
              departure: .unavailable(reason: "End of trip"), remainingSoCPercent: estimate(38))
    ], departure: estimate(deadline.addingTimeInterval(-2_820)), totalEnergyWh: estimate(28))
    let dinner = ProposedItineraryCard(title: "Dinner · Northgate", plan: plan,
        feasibility: .init(status: .feasible, minimumSoCPercent: estimate(38)))
    let details = CopilotTripDetails(rackName: "College Main bike rack",
        rack: .init(latitude: 30.6191, longitude: -96.3465),
        outboundRide: estimate(360), outboundWalk: estimate(120), returnRide: estimate(420),
        returnWalk: estimate(120), dwell: estimate(1_500), returnCharge: estimate(38),
        reserve: estimate(25), latestDeparture: estimate(deadline.addingTimeInterval(-2_520)))
    ride.copilot.entries = [
        .init(message: .init(role: .rider, text: "Find food. Back at Hullabaloo Hall by 7 PM with 25% reserve.",
                             createdAt: .now)),
        .init(message: .init(role: .assistant, text: "This dinner stop fits your return deadline and reserve.",
                             createdAt: .now, itinerary: dinner),
              scooterSource: .stale(lastMeasured: .now.addingTimeInterval(-900)), details: details)
    ]
    ride.planning.start = { _, _ in true }
    return ride
}

#Preview("Hullabaloo Hall · 7 PM · 25% reserve") {
    CopilotSheetView(ride: dinnerPreview())
}
#endif
