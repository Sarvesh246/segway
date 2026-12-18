import SwiftUI

/// Supplied by the shared engines. No range, itinerary or charging math lives in the UI.
struct ParkedSnapshot {
    struct Band: Equatable, Sendable {
        let optimistic, realistic, conservative: Double
    }

    struct Charging {
        var pluggedIn: ProvenancedValue<Bool>
        var watts: ProvenancedValue<Double>
        var eighty, full: ProvenancedValue<Date>
        var guardEnabled: Bool
        var tonight: ProvenancedValue<String>?
    }

    var telemetry = ScooterTelemetry.unavailable(reason: "No connection")
    var connected = false
    var range: ProvenancedValue<Band> = .unavailable(reason: "No prediction")
    var reserve: ProvenancedValue<Double> = .unavailable(reason: "No reserve")
    /// The most recent live range, kept for display while offline.
    var lastRange: ProvenancedValue<Band> = .unavailable(reason: "No prediction")
    var departure: ProposedItineraryCard?
    var departureAlert: DepartureAlert? = nil
    var charging: Charging?
    var parking: ParkedCardItem?
    var photo: UIImage?
    var errand: ProvenancedValue<String>?
    var errandPairing: CrossDayErrandPairing? = nil

    var awaitingStop = false

    var stopped: Bool {
        connected && telemetry.speedMPH.live == 0
    }

    var moving: Bool { connected && (telemetry.speedMPH.live.map { $0 != 0 } ?? awaitingStop) }

    var activeCharge: Charging? {
        connected && charging?.pluggedIn.live == true ? charging : nil
    }

    enum Card: Hashable { case departure, charging, parking, errand }

    var cards: [Card] {
        var result = [Card]()
        if departure?.plan.departure.value != nil { result.append(.departure) }
        if activeCharge != nil { result.append(.charging) }
        if !connected, parking != nil { result.append(.parking) }
        if errand?.value != nil { result.append(.errand) }
        return Array(result.prefix(2))
    }

    mutating func applyDatebookIntelligence(itinerary: DailyItineraryResult?, errand: CrossDayErrandPairing?) {
        departure = itinerary?.itineraryCard
        departureAlert = itinerary?.departureAlert
        if var active = charging {
            active.tonight = itinerary?.tonightChargingPrompt
            charging = active
        }
        errandPairing = errand
        self.errand = errand.map { .estimated($0.summaryText, confidence: 0.8, sampleCount: 1) }
    }
}

extension ProvenancedValue {
    var live: T? {
        if case .measured = provenance { return value }
        return nil
    }

    func displayed(connected: Bool) -> Self {
        if !connected, case .measured(let date) = provenance, let value {
            return .stale(value, lastMeasured: date)
        }
        return self
    }
}

enum ParkedAction {
    case connectBLE, release, lock(Bool), headlight(Bool), mode(RideMode), gear(E3Gear), chooseRGB, wake, powerOff
    case deckLights(Bool)
    case chargeGuard(Bool), tonight, walkBack(ParkedCardItem), reviewErrand, copilot
    case open(Drawer)

    enum Drawer: String, CaseIterable {
        case planner = "Map & Trip Planner"
        case controls = "Scooter Controls & Lights"
        case battery = "Battery & Charging"
        case history = "Ride History & Insights"
        case settings = "Settings & Setup"
        case developer = "Developer / Register Lab"

        static var homeCases: [Drawer] {
            [.planner, .controls, .battery, .history, .settings]
        }

        var icon: String {
            switch self {
            case .planner: "map"
            case .controls: "slider.horizontal.3"
            case .battery: "battery.75percent"
            case .history: "chart.xyaxis.line"
            case .settings: "gearshape"
            case .developer: "chevron.left.forwardslash.chevron.right"
            }
        }
    }
}

struct ParkedContextualCard: View {
    private typealias S = DesignSystem.Spacing
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography

    let card: ParkedSnapshot.Card
    let data: ParkedSnapshot
    let send: ((ParkedAction) -> Void)?
    var openDrawer: ((ParkedAction.Drawer) -> Void)?
    @State private var zoomedPhoto = false

    var body: some View {
        VStack(alignment: .leading, spacing: S.sm) {
            switch card {
            case .departure:
                if let trip = data.departure {
                    Label("Next departure", systemImage: "clock").foregroundStyle(P.textSecondary)
                    time(trip.title, trip.plan.departure)
                    if let ready = data.departureAlert?.startGettingReadyAt, ready.value != nil {
                        time("Start getting ready", ready)
                    }
                    if let wh = trip.plan.totalEnergyWh.value {
                        TelemetryReadout(reading: trip.plan.totalEnergyWh, font: F.pill) {
                            Text("Daily drain · \(Int($0.rounded())) Wh")
                        }.accessibilityValue("\(Int(wh.rounded())) Wh")
                    }
                    if let openDrawer {
                        Button { openDrawer(.planner) } label: {
                            Text("Review trip").gloveTapTarget().foregroundStyle(P.powerDrawAccent)
                        }.disabled(data.moving)
                    } else { action("Review trip", .open(.planner)) }
                }
            case .charging:
                if let charge = data.activeCharge { charging(charge) }
            case .parking:
                Label("Disconnected", systemImage: "antenna.radiowaves.left.and.right.slash")
                    .foregroundStyle(P.caution)
                if let rack = data.parking { parking(rack) }
                else { Text("No saved parking location").foregroundStyle(P.textSecondary) }
            case .errand:
                if let errand = data.errand {
                    Label("Plan across days", systemImage: "calendar")
                    TelemetryReadout(reading: errand, font: F.detail) { Text($0) }
                    if let extra = data.errandPairing?.extraWh, extra.value != nil {
                        TelemetryReadout(reading: extra, font: F.pill) {
                            Text("Added energy · +\(Int($0.rounded())) Wh")
                        }
                    }
                    action("Review errand", .reviewErrand)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cockpitCard()
    }

    private func action(_ label: String, _ intent: ParkedAction) -> some View {
        Button { send?(intent) } label: {
            HStack {
                Text(label)
                Spacer()
                Image(systemName: "arrow.up.right")
            }.gloveTapTarget()
        }
        .foregroundStyle(P.powerDrawAccent)
        .disabled(send == nil || data.moving)
    }

    private func time(_ label: String, _ date: ProvenancedValue<Date>) -> some View {
        HStack {
            Text(label)
            Spacer()
            if let value = date.value {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(value.formatted(date: .abbreviated, time: .shortened))
                        .font(F.detail)
                        .foregroundStyle(date.provenance.isStale ? P.staleText : P.textPrimary)
                    if date.provenance.isStale {
                        Text(date.provenance.relativeStaleLabel())
                            .font(F.pill)
                            .foregroundStyle(P.staleText)
                    }
                }
            } else {
                Text("—").font(F.detail).foregroundStyle(P.staleText)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(date.provenance.label)
    }

    @ViewBuilder private func charging(_ charge: ParkedSnapshot.Charging) -> some View {
        HStack {
            Label("Plugged in", systemImage: "bolt.fill").foregroundStyle(P.regen)
                .provenancePill(for: charge.pluggedIn)
            Spacer()
            TelemetryReadout(reading: charge.watts) {
                Text("\($0, format: .number.precision(.fractionLength(0...1))) W")
            }
        }
        time("80%", charge.eighty)
        time("100%", charge.full)
        if let openDrawer {
            Button { openDrawer(.battery) } label: {
                Label("Charge Guard settings", systemImage: "bolt.shield").gloveTapTarget()
            }.disabled(data.moving)
        } else {
            Toggle("Charge Guard", isOn: Binding(
                get: { charge.guardEnabled }, set: { send?(.chargeGuard($0)) }
            ))
            .tint(P.regen).gloveTapTarget().disabled(!data.stopped || send == nil)
        }
        if let prompt = charge.tonight, prompt.value != nil {
            TelemetryReadout(reading: prompt, font: F.detail) { Text($0) }
            action("Plan tonight for tomorrow", .tonight).disabled(!data.stopped)
        }
    }

    @ViewBuilder private func parking(_ rack: ParkedCardItem) -> some View {
        time(rack.title, rack.parkedAt.displayed(connected: data.connected))
        HStack(spacing: S.sm) {
            if rack.coordinate.isValid {
                miniMap(rack).allowsHitTesting(false).accessibilityHidden(true)
            }
            if let photo = data.photo {
                Button { zoomedPhoto = true } label: {
                    Image(uiImage: photo).resizable().scaledToFill()
                        .frame(width: DesignSystem.Dashboard.mapHeight, height: DesignSystem.Dashboard.mapHeight)
                        .clipped()
                }
                .accessibilityLabel("Saved rack photo")
                .accessibilityHint("Shows the photo full screen")
                .fullScreenCover(isPresented: $zoomedPhoto) { RackPhotoViewer(photo: photo) }
            }
        }
        .frame(height: DesignSystem.Dashboard.mapHeight)
        .clipShape(RoundedRectangle(cornerRadius: DesignSystem.Metrics.controlRadius))
        if rack.coordinate.isValid { action("Walk Back", .walkBack(rack)) }
    }

    @ViewBuilder private func miniMap(_ rack: ParkedCardItem) -> some View {
        RideMap(
            camera: .init(target: rack.coordinate, tilt: 0),
            layers: .init(racks: [.init(title: rack.title, coordinate: rack.coordinate)]),
            interactive: false
        )
    }
}
