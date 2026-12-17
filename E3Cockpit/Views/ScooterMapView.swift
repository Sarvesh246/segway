import SwiftUI

struct ScooterMapView: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics
    let ride: CockpitRide
    @Environment(\.dismiss) private var dismiss
    @State private var mode = ReachMode.roundTrip
    @State private var range = true
    @State private var corridor = false
    @State private var racks = true
    @State private var grades = false
    @State private var planner = false
    @State private var copilot = false
    @State private var selection: UUID?
    @State private var inset: CGFloat = 0

    init(ride: CockpitRide, selected: UUID? = nil) {
        self.ride = ride
        _selection = State(initialValue: selected)
    }

    private var session: TripPlanning { ride.planning }
    private var snapshot: TripMapSnapshot { session.maps[mode] ?? TripMapSnapshot() }
    private var options: [TripMapSnapshot.Option] {
        snapshot.options.filter { $0.candidate.stop.coordinate.isValid && (!$0.isRack || racks) }
    }
    private var layers: GoogleMapBridgeView.Layers {
        .init(
            segments: (corridor ? snapshot.corridor : []) + (grades ? snapshot.steepGrades : []),
            envelopes: range ? snapshot.bands?.outerFirst ?? [] : [],
            racks: options.map {
                let stop = $0.candidate.stop
                return .init(title: stop.title, coordinate: stop.coordinate, optionID: $0.id, isRack: $0.isRack)
            }
        )
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                map.ignoresSafeArea()
                if !ride.data.moving {
                    VStack(spacing: S.sm) {
                        toolbar
                        MapSources(camera: ride.camera.provenance, segments: layers.segments)
                        Spacer(minLength: S.xs)
                        VStack(spacing: S.sm) {
                            if let option = options.first(where: { $0.id == selection }) {
                                ViewThatFits(in: .vertical) {
                                    card(option).fixedSize(horizontal: false, vertical: true)
                                    ScrollView { card(option) }
                                }
                                .frame(maxHeight: geometry.size.height * DesignSystem.MapStyle.cardFraction,
                                       alignment: .bottom)
                            } else {
                                actions
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { inset = $0 }
                    }
                    .padding(S.md)
                }
            }
        }
        .font(F.detail).monospacedDigit().buttonStyle(.plain)
        .foregroundStyle(P.textPrimary).preferredColorScheme(.dark)
        .sheet(isPresented: $planner) { MultiStopPlannerSheet(ride: ride) }
        .sheet(isPresented: $copilot) { CopilotSheetView(ride: ride, onStart: { dismiss() }) }
        .onChange(of: ride.data.moving) { _, moving in
            if moving { planner = false; selection = nil; copilot = false }
        }
    }

    @ViewBuilder private var map: some View {
        let camera = GoogleMapBridgeView.Camera(target: ride.trackingCamera.target,
                                                 zoom: DesignSystem.MapStyle.zoom, tilt: 0)
        GoogleMapBridgeView(camera: camera, tracking: false, layers: layers,
                            interactive: !ride.data.moving, riding: ride.data.moving,
                            bottomInset: inset + S.xl, showPosition: ride.showPosition,
                            onSelect: { selection = $0 })
    }

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: S.xs) {
            HStack(spacing: 0) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").gloveTapTarget()
                }.accessibilityLabel("Close map")
                Menu {
                    Toggle("Range Reachability", isOn: $range)
                    ForEach(ReachMode.allCases, id: \.self) { item in
                        Button {
                            mode = item
                            range = true
                            selection = nil
                        } label: {
                            Label(item.rawValue, systemImage: mode == item && range ? "checkmark" : "circle")
                        }
                    }
                } label: {
                    VStack(spacing: S.xs) {
                        Image(systemName: "circle.dashed")
                        Text(range ? mode.rawValue : "Range off").font(F.pill)
                    }
                    .foregroundStyle(range ? P.powerDrawAccent : P.textSecondary)
                    .frame(maxWidth: .infinity).gloveTapTarget()
                }.accessibilityLabel("Range Reachability")
                layer("Detour Corridor", "point.topleft.down.to.point.bottomright.curvepath", $corridor)
                layer("Smart Bike Racks", "bicycle", $racks)
                layer("Steep Grades", "mountain.2", $grades)
            }
            .background(P.surface1, in: RoundedRectangle(cornerRadius: M.cardRadius))
            .overlay(RoundedRectangle(cornerRadius: M.cardRadius).strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
            if range {
                Group {
                    if let bands = snapshot.bands {
                        HStack(alignment: .top, spacing: S.sm) {
                            key("Conservative", bands.conservative)
                            key("Realistic", bands.realistic)
                            key("Optimistic", bands.optimistic)
                        }
                    } else {
                        Text("Range unavailable")
                    }
                }
                .font(F.pill).padding(S.sm)
                .background(P.surface1, in: RoundedRectangle(cornerRadius: M.controlRadius))
            }
        }
    }

    private func key(_ name: String, _ band: ReachabilityEnvelope) -> some View {
        VStack(spacing: S.xs) {
            Text(name)
            Rectangle().frame(height: DesignSystem.Dashboard.edgeWidth)
                .foregroundStyle(band.boundary.provenance.isStale ? P.stale : P.powerDrawAccent)
                .mask {
                    if band.dashed {
                        HStack(spacing: S.xs) {
                            ForEach(0..<6, id: \.self) { _ in Rectangle() }
                        }
                    } else { Rectangle() }
                }
            ProvenancePill(source: band.boundary.provenance)
        }.frame(maxWidth: .infinity)
    }

    private func layer(_ name: String, _ icon: String, _ enabled: Binding<Bool>) -> some View {
        Button {
            enabled.wrappedValue.toggle()
            selection = nil
        } label: {
            Image(systemName: icon).gloveTapTarget()
                .foregroundStyle(enabled.wrappedValue ? P.powerDrawAccent : P.textSecondary)
                .background(enabled.wrappedValue ? P.surface2 : DesignSystem.Dashboard.transparent,
                            in: RoundedRectangle(cornerRadius: M.controlRadius))
        }
        .accessibilityLabel(name).accessibilityValue(enabled.wrappedValue ? "On" : "Off")
        .cockpitHaptic(trigger: enabled.wrappedValue)
    }

    private var actions: some View {
        HStack {
            Button { planner = true } label: {
                Label("Trip planner", systemImage: "list.number")
                    .padding(.horizontal, S.lg).gloveTapTarget().background(P.surface1, in: M.capsule)
            }
            Spacer()
            Button { copilot = !ride.data.moving } label: {
                Image(systemName: "waveform").font(F.reading).gloveTapTarget()
                    .background(P.surface2, in: Circle())
                    .overlay(Circle().strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
            }.accessibilityLabel("Copilot").disabled(ride.data.moving)
        }
    }

    private func card(_ option: TripMapSnapshot.Option) -> some View {
        let trip = option.candidate
        return VStack(alignment: .leading, spacing: S.sm) {
            HStack {
                Text(trip.stop.title).font(F.reading)
                Spacer()
                Button { selection = nil } label: {
                    Image(systemName: "xmark").gloveTapTarget()
                }.accessibilityLabel("Dismiss destination")
            }
            TelemetryReadout(reading: trip.addedDuration, font: F.detail) {
                Text("\(signed($0 / 60)) min")
            }
            TelemetryReadout(reading: trip.addedEnergyWh, font: F.detail) {
                Text("\(signed($0)) Wh")
            }
            TelemetryReadout(reading: option.batterySavingsPercent, font: F.detail) {
                Text("\($0 >= 0 ? "Saves" : "Uses") \(abs($0).formatted())% battery")
            }
            TelemetryReadout(reading: option.durationBandMinutes, font: F.detail) { band in
                Text("Trip · \(band.lowerBound.formatted())–\(band.upperBound.formatted()) min")
            }
            if case .estimated(let confidence, _) = option.durationBandMinutes.provenance {
                Text("\(confidence.formatted(.percent)) confidence").font(F.pill).foregroundStyle(P.textSecondary)
            }
            Button {
                guard !ride.data.moving, let start = session.start else { return }
                if start(trip, mode) { dismiss() }
            } label: {
                Label("Start route", systemImage: "location.fill")
                    .frame(maxWidth: .infinity).gloveTapTarget()
                    .foregroundStyle(P.canvas).background(P.powerDraw, in: M.capsule)
            }.disabled(session.start == nil || trip.feasibility.status != .feasible)
        }.cockpitCard()
    }

    private func signed(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)).sign(strategy: .always()))
    }
}

#if DEBUG
#Preview("Texas A&M · Campus range") {
    ScooterMapView(ride: CampusPlanningPreview.makeRide())
}

#Preview("Texas A&M · Rack detour") {
    let ride = CampusPlanningPreview.makeRide()
    ScooterMapView(ride: ride, selected: ride.planning.maps[.roundTrip]?.options.last?.id)
}
#endif
