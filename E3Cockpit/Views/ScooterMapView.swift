import SwiftData
import SwiftUI

struct ScooterMapView: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics
    let ride: CockpitRide
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Query(sort: \TripTemplate.name) private var templates: [TripTemplate]
    @Query private var profiles: [IntelligenceProfile]
    private var host: Stage6PlanningHost { ride.planning.host }
    @State private var liveSession = MapLiveSession()
    @State private var mapsState = MapsState.shared
    @State private var detourCategory: DetourCategory?
    @State private var searchingDetours = false
    @AppStorage("maps.mode") private var mode = ReachMode.roundTrip
    @AppStorage("maps.range") private var range = false
    @AppStorage("maps.corridor") private var corridor = false
    @AppStorage("maps.racks") private var racks = true
    @AppStorage("maps.grades") private var grades = false
    @AppStorage("maps.google") private var google = false
    @State private var reload = 0
    @State private var preferences = false
    @State private var search = false
    @State private var destination: StopNode?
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
        snapshot.options.filter { $0.candidate.stop.coordinate.isValid && ($0.isRack ? racks : corridor && useGoogle) }
    }
    private var layers: GoogleMapBridgeView.Layers {
        let pins: [GoogleMapBridgeView.Rack] = racks ? liveSession.nearbyRacks.map {
            .init(title: $0.title, coordinate: $0.coordinate, optionID: $0.id)
        } : []
        return .init(
            segments: (corridor ? snapshot.corridor : []) + (grades ? snapshot.steepGrades : []),
            envelopes: range && ride.showPosition ? snapshot.bands?.outerFirst ?? [] : [],
            racks: pins + options.map {
                let stop = $0.candidate.stop
                return .init(title: stop.title, coordinate: stop.coordinate, optionID: $0.id, isRack: $0.isRack)
            }
        )
    }

    private var useGoogle: Bool { google && mapsState.hasSavedKey && mapsState.isSDKActive }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                P.canvas.ignoresSafeArea()
                map.id(reload).ignoresSafeArea()
                if !ride.data.moving {
                    VStack(spacing: S.sm) {
                        toolbar
                        if corridor && useGoogle {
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
                        MapSources(camera: ride.camera.provenance, segments: layers.segments,
                                   locationDenied: liveSession.locationDenied)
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
        .sheet(isPresented: $preferences) {
            DrawerLayout(title: "Map settings", moving: ride.data.moving) {
                MapPreferences(hasGrades: !snapshot.steepGrades.isEmpty)
                Section("If streets don’t appear") {
                    Button("Reload map") {
                        preferences = false
                        liveSession.recenter(ride: ride)
                        reload += 1
                    }
                    if ride.showPosition, let point = ride.camera.live?.target {
                        Button("Open location in Apple Maps") { RideMap.openLocation(point) }
                    }
                }.drawerRows()
            }.presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $search) { DestinationSearch(ride: ride) }
        .sheet(item: $destination) { stop in DestinationSearch(ride: ride, destination: stop) }
        .sheet(isPresented: $planner) { MultiStopPlannerSheet(ride: ride) }
        .sheet(isPresented: $copilot) { CopilotSheetView(ride: ride, onStart: { dismiss() }) }
        .onChange(of: ride.data.moving) { _, moving in
            if moving { planner = false; selection = nil; copilot = false }
        }
        .task(id: liveSession.refreshToken(ride: ride, templates: templates, sdkActive: mapsState.isSDKActive) + String(racks)) {
            liveSession.loadRacks(near: racks && ride.showPosition ? ride.camera.live?.target : nil, container: context.container)
            await liveSession.syncReachability(host: host, ride: ride, templates: templates,
                                             profile: profiles.first, sdkActive: mapsState.isSDKActive)
        }
        .onAppear {
            if mapsState.hasSavedKey { _ = GoogleMapBridgeView.configured }
            liveSession.start(ride: ride)
        }
        .onChange(of: google) { selection = nil }
        .onChange(of: mode) { selection = nil }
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
        RideMap(camera: camera, tracking: false, layers: layers,
                            interactive: !ride.data.moving, riding: ride.data.moving,
                            recenter: liveSession.recenterCount,
                            bottomInset: inset + S.xl, showPosition: ride.showPosition,
                            onSelect: { id in
                                if let rack = liveSession.nearbyRacks.first(where: { $0.id == id }) {
                                    destination = rack
                                } else { selection = id }
                            }, useGoogle: useGoogle)
    }

    private var toolbar: some View {
        VStack(alignment: .leading, spacing: S.xs) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").gloveTapTarget().background(P.surface1, in: Circle())
                }.accessibilityLabel("Close map")
                Spacer()
                Button { preferences = true } label: {
                    Label("Map settings", systemImage: "slider.horizontal.3")
                        .padding(.horizontal, S.lg).gloveTapTarget().background(P.surface1, in: Capsule())
                }
            }
            if range && ride.showPosition && ride.data.telemetry.stateOfChargePercent.live != nil {
                RangeReachabilityBanner(ride: ride, bands: snapshot.bands)
            }
        }
    }

    private var actions: some View {
        VStack(alignment: .trailing, spacing: S.sm) {
            Button { liveSession.recenter(ride: ride) } label: {
                Image(systemName: "location.fill").font(F.reading).gloveTapTarget()
                    .background(P.surface1, in: Circle())
            }.accessibilityLabel("Center on my location")
            VStack(spacing: S.xs) {
                if range && ride.data.telemetry.stateOfChargePercent.live == nil {
                    Text("Turn on and connect the scooter for battery range.").font(F.pill).foregroundStyle(P.textSecondary)
                }
                Button { search = true } label: {
                    HStack {
                        Label("Where to?", systemImage: "magnifyingglass")
                        Spacer()
                        Image(systemName: "arrow.up.right")
                    }.padding(.horizontal, S.lg).gloveTapTarget()
                        .background(P.surface2, in: Capsule())
                }
                HStack {
                    Button { planner = true } label: {
                        Label("Trips", systemImage: "list.number").gloveTapTarget()
                    }
                    Spacer()
                    Button { copilot = true } label: {
                        Label("Copilot", systemImage: "waveform").gloveTapTarget()
                    }
                }.padding(.horizontal, S.md)
            }.padding(S.sm).background(P.surface1, in: RoundedRectangle(cornerRadius: M.cardRadius))
        }
    }

    private func card(_ option: TripMapSnapshot.Option) -> some View {
        let trip = option.candidate
        return ScooterMapOptionCard(
            option: option,
            moving: ride.data.moving,
            canStart: session.startCycling != nil,
            onDismiss: { selection = nil },
            onAdd: {
                Task {
                    await host.insertDetour(trip, ride: ride, profile: profiles.first)
                    selection = nil
                    planner = true
                }
            },
            onStart: {
                guard !ride.data.moving else { return }
                destination = trip.stop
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
