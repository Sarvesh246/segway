import SwiftData
import SwiftUI

struct ScooterMapView: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics
    let ride: CockpitRide
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \TripTemplate.name) private var templates: [TripTemplate]
    @Query private var profiles: [IntelligenceProfile]
    @State private var host = Stage6PlanningHost()
    @State private var liveSession = MapLiveSession()
    @State private var mapsState = MapsState.shared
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

    private var mapsReady: Bool {
        mapsState.isSDKActive || GoogleMapBridgeView.configured
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                P.canvas.ignoresSafeArea()
                if mapsReady { map.ignoresSafeArea() }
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
                        if mapsReady {
                            MapSources(camera: ride.camera.provenance, segments: layers.segments,
                                       locationDenied: liveSession.locationDenied)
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
        .task(id: liveSession.refreshToken(ride: ride, templates: templates, sdkActive: mapsState.isSDKActive)) {
            await liveSession.syncReachability(host: host, ride: ride, templates: templates,
                                             profile: profiles.first, sdkActive: mapsState.isSDKActive)
        }
        .onAppear { liveSession.start(ride: ride) }
        .onDisappear { liveSession.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                liveSession.refreshPermission(ride: ride)
                mapsState.refresh()
            }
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
                            recenter: liveSession.recenterCount,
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
            if range && mapsReady {
                RangeReachabilityBanner(ride: ride, bands: snapshot.bands)
            }
        }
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
            Button { liveSession.recenter(ride: ride) } label: {
                Image(systemName: "location.fill").font(F.reading).gloveTapTarget()
                    .background(P.surface2, in: Circle())
                    .overlay(Circle().strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
            }.accessibilityLabel("Center on my location")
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
