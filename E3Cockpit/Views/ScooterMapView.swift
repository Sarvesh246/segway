import SwiftData
import SwiftUI

struct ScooterMapView: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics
    let ride: CockpitRide
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \TripTemplate.name) private var templates: [TripTemplate]
    @Query private var profiles: [IntelligenceProfile]
    @State private var host = Stage6PlanningHost()
    @State private var detourCategory: DetourCategory?
    @State private var searchingDetours = false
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
                P.canvas.ignoresSafeArea()
                if GoogleMapBridgeView.configured { map.ignoresSafeArea() }
                if !ride.data.moving {
                    VStack(spacing: S.sm) {
                        toolbar
                        if corridor {
                            DetourCategoryBar(selected: $detourCategory, isLoading: searchingDetours,
                                              error: host.lastDetourError) { category in
                                Task {
                                    searchingDetours = true
                                    await host.searchDetours(category: category, ride: ride,
                                                             profile: profiles.first,
                                                             apiKey: MapsConfiguration.key)
                                    searchingDetours = false
                                }
                            }
                        }
                        if GoogleMapBridgeView.configured {
                            MapSources(camera: ride.camera.provenance, segments: layers.segments)
                        } else {
                            Spacer(minLength: S.xs)
                            ScrollView { MapsSetupCard() }.scrollIndicators(.hidden)
                        }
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
        .task {
            await host.launchIfNeeded(ride: ride, templates: templates, profile: profiles.first,
                                      apiKey: MapsConfiguration.key)
        }
        .onChange(of: templates) { _, updated in
            ride.planning.templates = updated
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
            if range && GoogleMapBridgeView.configured {
                Group {
                    if let bands = snapshot.bands, ride.data.connected, ride.data.telemetry.stateOfChargePercent.live != nil {
                        HStack(alignment: .top, spacing: S.sm) {
                            key("Conservative", bands.conservative)
                            key("Realistic", bands.realistic)
                            key("Optimistic", bands.optimistic)
                        }
                    } else {
                        Text("Range unavailable · Waiting for battery and route data")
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
        return ScooterMapOptionCard(
            option: option,
            moving: ride.data.moving,
            canStart: session.start != nil,
            onDismiss: { selection = nil },
            onAdd: {
                Task {
                    await host.insertDetour(trip, ride: ride, profile: profiles.first)
                    selection = nil
                    planner = true
                }
            },
            onStart: {
                guard !ride.data.moving, let start = session.start else { return }
                if start(trip, mode) { dismiss() }
            }
        )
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
