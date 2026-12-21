import MapKit
import SwiftData
import SwiftUI

struct DestinationSearch: View {
    typealias P = DesignSystem.Palette
    typealias S = DesignSystem.Spacing
    typealias F = DesignSystem.Typography
    let ride: CockpitRide
    var destination: StopNode?
    var itinerary: [StopNode] = []
    var initialQuery: String?
    @Environment(\.dismiss) var dismiss
    @Query var profiles: [IntelligenceProfile]
    @Query(sort: \TripRecord.rideStartedAt, order: .reverse) var records: [TripRecord]
    @AppStorage("controls.metric") var metric = false
    @AppStorage("maps.return") var includeReturn = false
    @State var query = ""
    @State var matches: [DestinationMatch] = []
    @State var pinned: [PinnedDestination] = QuickDestinationStore.load()
    @State var selected: [StopNode] = []
    @State var origin: GeoCoordinate?
    @State var stages: [TripEngine.Stage] = []
    @State var conditions = 1.0
    @State var loading = false
    @State var message: String?
    @State var retry = 0
    @FocusState private var focused: Bool

    static func stops(_ visits: [StopNode], from here: GeoCoordinate, returning: Bool) -> [StopNode] {
        guard returning, let last = visits.last, last.coordinate.distance(to: here) > 20 else { return visits }
        return visits + [StopNode(title: "Return to start", coordinate: here)]
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: S.md) {
                if selected.isEmpty {
                    search
                    requestStatus
                } else {
                    ScrollView {
                        VStack(spacing: S.md) { preview; requestStatus }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(S.lg).background(P.canvas).monospacedDigit()
            .navigationTitle(selected.first?.title ?? "Where to?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                if !selected.isEmpty && destination == nil && itinerary.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Search") { selected = []; focused = true }
                    }
                }
            }
        }
        .obsidianSheetChrome()
        .tint(P.powerDrawAccent)
        .animation(DesignSystem.Motion.snappy, value: loading)
        .animation(DesignSystem.Motion.snappy, value: selected.isEmpty)
        .onAppear {
            selected = destination.map { [$0] } ?? itinerary
            if let initialQuery, query.isEmpty { query = initialQuery }
            focused = selected.isEmpty && initialQuery == nil
        }
        .onChange(of: ride.showPosition) { _, available in
            // A search opened by Copilot can start before the first fix; rank it again near the rider.
            if available && selected.isEmpty && initialQuery != nil { retry += 1 }
            if available && !selected.isEmpty && stages.isEmpty && !loading { retry += 1 }
        }
        .task(id: "\(query)|\(selected.map(\.id.uuidString).joined())|\(includeReturn)|\(retry)") {
            await refresh()
        }
    }

    @ViewBuilder private var search: some View {
        HStack(spacing: S.sm) {
            Image(systemName: "magnifyingglass")
                .font(F.detail)
                .foregroundStyle(P.textSecondary)
            TextField("Place or address", text: $query)
                .focused($focused).submitLabel(.search)
                .onSubmit { focused = false; retry += 1 }
            if !query.isEmpty {
                Button {
                    query = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(P.textTertiary)
                        .gloveTapTarget()
                }
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, S.lg).padding(.trailing, S.sm)
        .frame(minHeight: DesignSystem.Metrics.controlRadius * 4)
        .background(P.surface1, in: Capsule())
        .overlay(Capsule().strokeBorder(P.hairline, lineWidth: DesignSystem.Metrics.hairlineWidth))
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedQuery.isEmpty && !pinned.isEmpty {
            VStack(alignment: .leading, spacing: S.sm) {
                Text("Quick Destinations")
                    .font(F.pill)
                    .foregroundStyle(P.textSecondary)
                ForEach(pinned) { place in
                    HStack(spacing: S.sm) {
                        Button {
                            focused = false
                            selected = [StopNode(title: place.title, coordinate: place.coordinate)]
                        } label: {
                            HStack(spacing: S.sm) {
                                Image(systemName: "pin.fill")
                                    .font(F.pill)
                                    .foregroundStyle(P.powerDrawAccent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(place.title).font(F.detail).foregroundStyle(P.textPrimary)
                                    if let sub = place.subtitle {
                                        Text(sub).font(F.pill).foregroundStyle(P.textSecondary)
                                    }
                                }
                                Spacer()
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .gloveTapTarget()
                        }
                        .buttonStyle(.cockpitPress)
                        Button {
                            pinned = QuickDestinationStore.remove(id: place.id)
                        } label: {
                            Image(systemName: "xmark.circle")
                                .font(F.pill)
                                .foregroundStyle(P.textTertiary)
                                .gloveTapTarget()
                        }
                        .buttonStyle(.cockpitPress)
                        .accessibilityLabel("Unpin \(place.title)")
                    }
                    .padding(.horizontal, S.md)
                    .cardSurface(DesignSystem.Metrics.controlRadius)
                }
            }
        } else if trimmedQuery.count < 2 {
            Text("Enter at least two characters. Try a street, campus building or business.")
                .drawerNote().frame(maxWidth: .infinity, alignment: .leading)
        }
        ScrollView {
            LazyVStack(alignment: .leading) {
                ForEach(matches) { match in
                    HStack(spacing: S.sm) {
                        Button {
                            focused = false
                            selected = [StopNode(title: match.title, coordinate: match.coordinate)]
                        } label: {
                            VStack(alignment: .leading, spacing: S.xs) {
                                Text(match.title).font(F.detail)
                                if let distance = distanceText(to: match.coordinate) {
                                    Text(distance).font(F.pill).foregroundStyle(P.powerDrawAccent)
                                }
                                if let subtitle = match.subtitle {
                                    Text(subtitle).font(F.pill).foregroundStyle(P.textSecondary)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).gloveTapTarget()
                        }.buttonStyle(.cockpitPress)
                        let isPinned = QuickDestinationStore.isPinned(match, in: pinned)
                        Button {
                            pinned = QuickDestinationStore.toggle(match)
                        } label: {
                            Image(systemName: isPinned ? "pin.fill" : "pin")
                                .font(F.pill)
                                .foregroundStyle(isPinned ? P.powerDrawAccent : P.textSecondary)
                                .gloveTapTarget()
                        }
                        .buttonStyle(.cockpitPress)
                        .accessibilityLabel(isPinned ? "Unpin \(match.title)" : "Pin \(match.title)")
                    }
                    Divider()
                }
            }
        }
    }

    @Environment(\.dynamicTypeSize) var typeSize

    @ViewBuilder private var requestStatus: some View {
        if loading {
            if selected.isEmpty {
                ObsidianSkeletonList(count: 3)
                    .transition(.opacity)
            } else {
                VStack(spacing: S.sm) {
                    RoundedRectangle(cornerRadius: DesignSystem.Metrics.cardRadius, style: .continuous)
                        .fill(P.surface1)
                        .frame(height: DesignSystem.Dashboard.scooterHeight)
                        .obsidianShimmer()
                    ObsidianSkeletonRow()
                }
                .transition(.opacity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Finding cycling directions")
            }
        }
        if let message {
            Text(message).foregroundStyle(P.caution)
            Button("Try again") { retry += 1 }.gloveTapTarget()
            if let stop = selected.first {
                Button("Cycling directions in Apple Maps") {
                    let target = item(stop.coordinate)
                    target.name = stop.title
                    target.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeCycling])
                }.gloveTapTarget().disabled(ride.data.moving)
            }
        }
    }

    private func distanceText(to point: GeoCoordinate) -> String? {
        guard let here = ride.riderPosition else { return nil }
        let miles = here.distance(to: point) / EnergyPredictor.metersPerMile
        let value = (metric ? miles * 1.609344 : miles).formatted(.number.precision(.fractionLength(1)))
        return value + (metric ? " km away" : " mi away")
    }

    private func item(_ point: GeoCoordinate) -> MKMapItem {
        MKMapItem(location: .init(latitude: point.latitude, longitude: point.longitude), address: nil)
    }

    private func refresh() async {
        loading = false
        message = nil
        stages = []
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selected.isEmpty || text.count >= 2 else {
            matches = []
            return
        }
        // Keep the previous results on screen while the next keystroke is debounced.
        loading = selected.isEmpty ? matches.isEmpty : true
        defer { if !Task.isCancelled { loading = false } }
        do {
            if selected.isEmpty {
                try await Task.sleep(for: .milliseconds(320))
                let found = try await DestinationSearchProvider.search(query: text, near: ride.camera.live?.target)
                try Task.checkCancellation()
                let here = ride.riderPosition
                matches = here.map { origin in
                    found.sorted { origin.distance(to: $0.coordinate) < origin.distance(to: $1.coordinate) }
                } ?? found
                if matches.isEmpty { message = "No matches. Try adding a city." }
            } else {
                guard let here = ride.camera.live?.target, ride.showPosition else {
                    message = "Waiting for your location. Allow precise location in iPhone Settings."
                    return
                }
                let stops = Self.stops(selected, from: here, returning: includeReturn)
                guard let legs = try await DestinationSearchProvider.stages(for: stops, from: here) else {
                    message = "No cycling route here. Choose another stop."
                    return
                }
                origin = here
                conditions = 1
                stages = legs
                if !legs.isEmpty {
                    let battery = previewBattery()
                    let factor = await RouteConditions.shared.factor(for: .joining(legs.map(\.ride)), battery: battery)
                    try Task.checkCancellation()
                    conditions = factor
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            message = selected.isEmpty ? "Check the spelling and your internet connection." :
                "Couldn’t find a cycling route. Check your connection or try a nearby destination."
        }
    }
}
