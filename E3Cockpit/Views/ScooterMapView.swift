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
    @AppStorage("maps.range") private var range = true
    @AppStorage("maps.corridor") private var corridor = false
    @AppStorage("maps.racks") private var racks = true
    @AppStorage("maps.grades") private var grades = false
    @AppStorage("controls.metric") private var metric = false
    @State private var reload = 0
    @State private var preferences = false
    @State private var search = false
    @State private var searchQuery: String?
    @State private var destination: StopNode?
    @State private var planner = false
    @State private var copilot = false
    @State private var selection: UUID?
    @State private var inset: CGFloat = 0

    private let startSearching: Bool
    private let onClose: (() -> Void)?

    init(ride: CockpitRide, selected: UUID? = nil, startSearching: Bool = false, onClose: (() -> Void)? = nil) {
        self.ride = ride
        self.startSearching = startSearching
        self.onClose = onClose
        _selection = State(initialValue: selected)
    }

    private func close() {
        if let onClose { onClose() } else { dismiss() }
    }

    private var session: TripPlanning { ride.planning }
    private var snapshot: TripMapSnapshot { session.maps[mode] ?? TripMapSnapshot() }
    private var options: [TripMapSnapshot.Option] {
        snapshot.options.filter { $0.candidate.stop.coordinate.isValid && ($0.isRack ? racks : corridor && useGoogle) }
    }
    private var exploreBubble: ExploreBubbleBuilder.Bubble? {
        guard range, ride.showPosition, ride.data.connected,
              ride.data.telemetry.stateOfChargePercent.live != nil,
              ride.data.telemetry.isScooterAwake.live != false else { return nil }
        return ExploreBubbleBuilder.build(
            origin: ride.camera.live?.target ?? ride.trackingCamera.target,
            bands: snapshot.bands,
            fallbackOneWayMiles: ride.data.range.map(\.realistic),
            mode: mode
        )
    }

    private var layers: GoogleMapBridgeView.Layers {
        let pins: [GoogleMapBridgeView.Rack] = racks ? liveSession.nearbyRacks.map {
            .init(title: $0.title, coordinate: $0.coordinate, optionID: $0.id)
        } : []
        return .init(
            segments: grades ? snapshot.steepGrades : [],
            envelopes: exploreBubble.map { [$0.envelope] } ?? [],
            racks: pins + options.map {
                let stop = $0.candidate.stop
                return .init(title: stop.title, coordinate: stop.coordinate, optionID: $0.id, isRack: $0.isRack)
            }
        )
    }

    private var useGoogle: Bool { mapsState.usesGoogle }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                P.canvas.ignoresSafeArea()
                map(compact: geometry.size.width > geometry.size.height).id(reload).ignoresSafeArea()
                if !ride.data.moving {
                    VStack(spacing: S.sm) {
                        toolbar(compact: geometry.size.width > geometry.size.height)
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
                        if geometry.size.width <= geometry.size.height { sources }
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
                                actions(compact: geometry.size.width > geometry.size.height)
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { inset = $0 }
                    }
                    .padding(S.md)
                }
            }
        }
        .font(F.detail).monospacedDigit().buttonStyle(.cockpitPress)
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
        .sheet(isPresented: $search, onDismiss: { searchQuery = nil }) {
            DestinationSearch(ride: ride, initialQuery: searchQuery)
        }
        .sheet(item: $destination) { stop in DestinationSearch(ride: ride, destination: stop) }
        .sheet(isPresented: $planner) { MultiStopPlannerSheet(ride: ride) }
        .sheet(isPresented: $copilot) { CopilotSheetView(ride: ride, onStart: { close() }) }
        .onChange(of: ride.sheetDismissals) {
            planner = false; copilot = false; preferences = false; search = false; destination = nil
        }
        .task(id: ride.mapRequest?.id) { await openRequest() }
        .onChange(of: ride.data.moving) { _, moving in
            if moving {
                planner = false; selection = nil; copilot = false
                preferences = false; search = false; destination = nil
            }
        }
        .task(id: liveSession.refreshToken(ride: ride, templates: templates, sdkActive: mapsState.isSDKActive) + String(racks)) {
            liveSession.loadRacks(near: racks && ride.showPosition ? ride.camera.live?.target : nil, container: context.container)
            await liveSession.syncReachability(host: host, ride: ride, templates: templates,
                                             profile: profiles.first, sdkActive: mapsState.isSDKActive)
        }
        .onAppear {
            if mapsState.hasSavedKey { _ = GoogleMapBridgeView.configured }
            liveSession.start(ride: ride)
            if startSearching { search = true }
        }
        .onChange(of: mapsState.provider) { selection = nil }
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

    /// Copilot's "navigate to": show results for the rider to choose from.
    private func openRequest() async {
        guard let request = ride.mapRequest else { return }
        selection = nil
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled, !ride.data.moving else { return }
        if let place = request.destination {
            destination = place
        } else {
            searchQuery = request.query
            search = true
        }
        ride.mapRequest = nil
    }

    private var sources: some View {
        MapSources(camera: ride.camera.provenance, segments: layers.segments, locationDenied: liveSession.locationDenied)
    }

    private func map(compact: Bool) -> some View {
        var camera = ride.overviewCamera
        if compact { camera.zoom += 1; camera.appleDistance = RideMap.distance(for: camera.zoom) / 2 }
        return RideMap(camera: camera, cameraController: liveSession.overview, tracking: ride.showPosition, layers: layers,
                            interactive: !ride.data.moving, riding: ride.data.moving,
                            recenter: liveSession.recenterCount,
                            bottomInset: inset + S.xl, riderPosition: ride.riderPosition,
                            onSelect: { id in
                                if let rack = liveSession.nearbyRacks.first(where: { $0.id == id }) {
                                    destination = rack
                                } else { selection = id }
                            }, useGoogle: useGoogle)
    }

    private func toolbar(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: S.xs) {
            HStack {
                Button { close() } label: {
                    Image(systemName: "xmark")
                        .gloveTapTarget()
                        .background(P.surface1.opacity(0.95), in: Circle())
                        .overlay(Circle().strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
                }.accessibilityLabel("Close map")
                if compact { sources }
                if compact, let bubble = exploreBubble {
                    ExploreBubblePill(mode: $mode, radiusMiles: bubble.radiusMiles, metric: metric)
                }
                Spacer()
                Button { preferences = true } label: {
                    Label("Map settings", systemImage: "slider.horizontal.3")
                        .padding(.horizontal, S.lg).gloveTapTarget()
                        .background(P.surface1.opacity(0.95), in: Capsule())
                        .overlay(Capsule().strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
                }
            }
            if !compact, let bubble = exploreBubble {
                ExploreBubblePill(mode: $mode, radiusMiles: bubble.radiusMiles, metric: metric)
            }
        }
    }

    private func actions(compact: Bool) -> some View {
        ScooterMapActionsOverlay(
            compact: compact,
            showBatteryHint: range && ride.data.telemetry.stateOfChargePercent.live == nil,
            isAutoFollowing: liveSession.overview.isAutoFollowing,
            onRecenter: { liveSession.recenter(ride: ride) },
            onSearch: { search = true },
            onPlanner: { planner = true },
            onCopilot: { copilot = true }
        )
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
