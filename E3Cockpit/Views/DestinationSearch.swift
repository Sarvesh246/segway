import MapKit
import SwiftData
import SwiftUI

struct DestinationSearch: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    let ride: CockpitRide
    var destination: StopNode?
    var itinerary: [StopNode] = []
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @AppStorage("controls.metric") private var metric = false
    @AppStorage("maps.return") private var includeReturn = false
    @State private var query = ""
    @State private var matches: [MKMapItem] = []
    @State private var selected: [StopNode] = []
    @State private var origin: GeoCoordinate?
    @State private var stages: [TripEngine.Stage] = []
    @State private var loading = false
    @State private var message: String?
    @State private var retry = 0
    @FocusState private var focused: Bool

    static func stops(_ visits: [StopNode], from here: GeoCoordinate, returning: Bool) -> [StopNode] {
        guard returning, let last = visits.last, last.coordinate.distance(to: here) > 20 else { return visits }
        return visits + [StopNode(title: "Return to start", coordinate: here)]
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: S.md) {
                if selected.isEmpty { search } else { preview }
                if loading { ProgressView(selected.isEmpty ? "Searching…" : "Finding cycling directions…") }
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
                Spacer(minLength: 0)
            }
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
        .preferredColorScheme(.dark).tint(P.powerDrawAccent)
        .onAppear {
            selected = destination.map { [$0] } ?? itinerary
            focused = selected.isEmpty
        }
        .onChange(of: ride.showPosition) { _, available in
            if available && !selected.isEmpty && stages.isEmpty && !loading { retry += 1 }
        }
        .task(id: "\(query)|\(selected.first?.id.uuidString ?? "")|\(includeReturn)|\(retry)") {
            await refresh()
        }
    }

    @ViewBuilder private var search: some View {
        TextField("Place or address", text: $query)
            .focused($focused).submitLabel(.search)
            .onSubmit { retry += 1 }
            .padding(S.lg).background(P.surface1, in: Capsule())
        ScrollView {
            LazyVStack(alignment: .leading) {
                ForEach(matches.indices, id: \.self) { index in
                    let item = matches[index]
                    Button {
                        let point = item.location.coordinate
                        focused = false
                        selected = [StopNode(title: item.name ?? query,
                                             coordinate: .init(latitude: point.latitude, longitude: point.longitude))]
                    } label: {
                        VStack(alignment: .leading, spacing: S.xs) {
                            Text(item.name ?? query).font(F.detail)
                            if let address = item.address?.fullAddress {
                                Text(address).font(F.pill).foregroundStyle(P.textSecondary)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).gloveTapTarget()
                    }.buttonStyle(.plain)
                    Divider()
                }
            }
        }
    }

    @ViewBuilder private var preview: some View {
        Toggle("Include the ride back", isOn: $includeReturn)
        if !stages.isEmpty, let origin {
            Map(interactionModes: [.pan, .zoom]) {
                ForEach(stages.indices, id: \.self) { index in
                    let stage = stages[index]
                    MapPolyline(coordinates: stage.ride.points.map(\.mapPoint))
                        .stroke(P.powerDrawAccent, lineWidth: 5)
                    Marker(stage.stop.title, coordinate: stage.rack.mapPoint)
                }
            }.clipShape(RoundedRectangle(cornerRadius: DesignSystem.Metrics.cardRadius))
            let miles = TripEngine.estimate(stages.reduce(0) { $0 + $1.ride.miles })
            let minutes = TripEngine.estimate(stages.reduce(0) { $0 + $1.ride.seconds } / 60)
            let solution = previewSolution(origin: origin, stages: stages)
            let arrival = solution.card.plan.visits.last?.remainingSoCPercent ?? .unavailable(reason: "Battery unavailable")
            HStack {
                TelemetryReadout(reading: miles) {
                    Text("\(metric ? $0 * 1.609344 : $0, format: .number.precision(.fractionLength(1))) \(metric ? "km" : "mi")")
                }
                Spacer()
                TelemetryReadout(reading: minutes) { Text("\(Int(ceil($0))) min") }
                Spacer()
                TelemetryReadout(reading: arrival) { Text("\(Int($0.rounded()))% arrival") }
            }
            HStack {
                Text(includeReturn ? "Round trip" : "One-way")
                if let reserve = ride.data.reserve.value {
                    Text("· Reserve \(reserve, format: .number.precision(.fractionLength(0)))%")
                }
            }.font(F.pill).foregroundStyle(P.textSecondary)
            if solution.card.feasibility.status == .infeasible && !ride.data.telemetry.stateOfChargePercent.displayed(connected: ride.data.connected).provenance.isStale {
                Text("This route would use your battery reserve. Charge first or choose a closer destination.")
                    .font(F.pill).foregroundStyle(P.caution)
            } else {
                Text(arrival.value == nil ? "Battery status unknown · Phone-only navigation ready. Check scooter access."
                    : "Cycling directions · Check scooter access. Times exclude stops.")
                    .font(F.pill).foregroundStyle(P.textSecondary)
            }
            Button {
                guard !ride.data.moving, ride.showPosition, let start = ride.planning.startCycling else { return }
                message = start(origin, stages)
                if message == nil { dismiss() }
            } label: {
                Label("Start ride", systemImage: "location.fill").frame(maxWidth: .infinity).gloveTapTarget()
                    .foregroundStyle(P.canvas).background(P.regen, in: Capsule())
            }.disabled(ride.data.moving || !ride.showPosition || ride.planning.startCycling == nil || ride.guidanceID != nil)
            if ride.guidanceID != nil { Text("End the current route in Cockpit first.").drawerNote() }
        }
    }

    private func refresh() async {
        loading = false
        message = nil
        matches = []
        stages = []
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selected.isEmpty || text.count >= 2 else { return }
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            if selected.isEmpty {
                try await Task.sleep(for: .milliseconds(320))
                let request = MKLocalSearch.Request()
                request.naturalLanguageQuery = text
                if let here = ride.camera.live?.target {
                    request.region = .init(center: here.mapPoint, latitudinalMeters: 25000, longitudinalMeters: 25000)
                }
                let response = try await MKLocalSearch(request: request).start()
                try Task.checkCancellation()
                matches = response.mapItems
                if matches.isEmpty { message = "No matches. Try adding a city." }
            } else {
                guard let here = ride.camera.live?.target, ride.showPosition else {
                    message = "Waiting for your location. Allow precise location in iPhone Settings."
                    return
                }
                var point = here
                var legs: [TripEngine.Stage] = []
                for stop in Self.stops(selected, from: here, returning: includeReturn) {
                    try Task.checkCancellation()
                    let request = MKDirections.Request()
                    request.source = item(point)
                    request.destination = item(stop.coordinate)
                    request.transportType = .cycling
                    let response = try await MKDirections(request: request).calculate()
                    try Task.checkCancellation()
                    guard let route = response.routes.first, route.distance > 0 else {
                        message = "No cycling route here. Choose another stop."
                        return
                    }
                    legs.append(.init(stop: stop, rackID: nil, rackName: stop.title, rack: stop.coordinate,
                                      ride: path(route), walk: nil, back: nil))
                    point = stop.coordinate
                }
                origin = here
                stages = legs
            }
        } catch {
            guard !Task.isCancelled else { return }
            message = selected.isEmpty ? "Check the spelling and your internet connection." :
                "Couldn’t find a cycling route. Check your connection or try a nearby destination."
        }
    }

    private func previewSolution(origin: GeoCoordinate, stages: [TripEngine.Stage]) -> TripEngine.Solution {
        let profile = (try? context.fetch(FetchDescriptor<IntelligenceProfile>()))?.first ?? IntelligenceProfile()
        let records = (try? context.fetch(FetchDescriptor<TripRecord>(sortBy: [SortDescriptor(\.rideStartedAt, order: .reverse)]))) ?? []
        let data = ride.data
        let reserve = data.reserve.value != nil ? data.reserve
            : EnergyPredictor.resolvedReservePercent(profile: profile, recentRecords: records)
        let battery = TripEngine.Battery(
            charge: data.telemetry.stateOfChargePercent.displayed(connected: data.connected),
            mode: data.telemetry.rideMode.displayed(connected: data.connected),
            capacity: EnergyPredictor.resolvedCapacityWh(learned: profile.usableCapacityWh),
            rates: profile.energyBaselines,
            reserve: reserve
        )
        return TripEngine.solve(
            title: stages.first?.stop.title ?? "Ride",
            origin: origin, stages: stages, battery: battery, now: .now, startNow: true
        )
    }

    private func item(_ point: GeoCoordinate) -> MKMapItem {
        MKMapItem(location: .init(latitude: point.latitude, longitude: point.longitude), address: nil)
    }

    private func path(_ route: MKRoute) -> TripEngine.Path {
        func coordinates(_ line: MKPolyline) -> [GeoCoordinate] {
            (0..<line.pointCount).map { index in
                let coordinate = line.points()[index].coordinate
                return .init(latitude: coordinate.latitude, longitude: coordinate.longitude)
            }
        }
        let steps: [TripEngine.Path.Step] = route.steps.compactMap { step in
            guard !step.instructions.isEmpty, let end = coordinates(step.polyline).last else { return nil }
            return .init(instruction: step.instructions, end: end)
        }
        return .init(points: coordinates(route.polyline), steps: steps, seconds: route.expectedTravelTime,
                     miles: route.distance / EnergyPredictor.metersPerMile)
    }
}
