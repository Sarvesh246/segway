import SwiftUI
import UIKit
import SwiftData

struct CockpitHUDView: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics
    private typealias F = DesignSystem.Typography
    let ride: CockpitRide
    var exit: () -> Void
    @Environment(\.modelContext) private var context
    @State private var recenter = 0
    @State private var tracker: LiveTripTracker?
    @Environment(\.scenePhase) private var phase
    @State private var locationDenied = false

    var body: some View {
        GeometryReader { bounds in
            let wide = bounds.size.width > bounds.size.height
            VStack(spacing: S.sm) {
                banner
                if wide {
                    HStack(spacing: S.sm) {
                        CockpitInstruments(ride: ride, expanded: bounds.size.height >= 360)
                            .frame(width: bounds.size.width * DesignSystem.HUD.stripFraction)
                        navigationMap
                    }
                } else {
                    CockpitInstruments(ride: ride, expanded: false)
                    navigationMap
                }
                if !ride.data.moving { controls }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, S.md).padding(.bottom, S.sm)
        }
        .foregroundStyle(P.textPrimary).font(F.detail).monospacedDigit()
        .background(P.canvas.ignoresSafeArea()).buttonStyle(.plain)
        .onAppear { syncTracker(); locationDenied = tracker?.locationDenied == true }
        .onChange(of: phase) { _, active in
            if active == .active { locationDenied = tracker?.locationDenied == true }
        }
        .onChange(of: ride.camera.provenance) { locationDenied = tracker?.locationDenied == true }
        .onChange(of: ride.stop != nil) { _, active in if active { syncTracker() } }
        .onDisappear {
            if ride.stop == nil { ride.finishRecording(in: context.container) }
        }
    }

    private var navigationMap: some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            CockpitMap(ride: ride, recenter: recenter)
                .clipShape(RoundedRectangle(cornerRadius: M.cardRadius))
                .overlay(alignment: .topLeading) {
                    MapSources(camera: ride.showPosition ? ride.camera.provenance : ride.camera.displayed(connected: false).provenance,
                               segments: ride.stop?.leg.segments ?? [],
                               locationDenied: locationDenied && !ride.data.moving)
                        .padding(S.sm)
                }
        }
    }

    private func syncTracker() {
        let active = tracker ?? ride.liveTracker ?? LiveTripTracker(ride: ride)
        tracker = active
        ride.liveTracker = active
        if !active.isTracking {
            let profile = ride.routeEnergyProfile
            active.startTracking(
                plannedRouteWh: profile?.plannedRouteWh,
                usableCapacityWh: profile?.usableCapacityWh,
                capacityProvenance: profile?.capacityProvenance,
                segmentProfile: profile?.segmentProfile ?? [],
                returnLegWh: profile?.returnLegWh
            )
        }
    }

    private var banner: some View {
        HStack(spacing: S.sm) {
            if let stop = ride.stop {
                let turn = stop.leg.turn
                Image(systemName: stop.walking ? "figure.walk" : turn.value?.symbol ?? "scooter")
                    .font(F.instrument).foregroundStyle(stop.walking ? P.regen : P.powerDraw)
                VStack(alignment: .leading, spacing: S.xs) {
                    Text(stop.walking ? "Walk to \(stop.destination)" :
                            (stop.rack.isRack ? "Rack · \(stop.rack.title)" : stop.destination))
                        .foregroundStyle(stop.walking ? P.regen : P.textSecondary)
                    Text(turn.value?.instruction ?? "Awaiting directions").font(F.reading).layoutPriority(1)
                        .foregroundStyle(turn.provenance.isStale ? P.staleText : P.textPrimary)
                    Text(turn.provenance.hudLabel).font(F.pill).foregroundStyle(turn.provenance.tint)
                }
            } else {
                VStack(alignment: .leading, spacing: S.xs) {
                    Label("Free ride", systemImage: "scooter").font(F.reading)
                    Text(ride.data.connected ? "E3 Pro connected" : "Scooter disconnected")
                        .font(F.pill).foregroundStyle(P.textSecondary)
                }
            }
            Spacer(minLength: 0)
            if !ride.data.moving {
                Button { if !ride.data.moving { exit() } } label: {
                    Image(systemName: "chevron.down").gloveTapTarget().background(P.surface2, in: M.capsule)
                }.accessibilityLabel("Exit cockpit")
            }
        }
        .lineLimit(2).minimumScaleFactor(DesignSystem.HUD.guidanceFit)
        .frame(minHeight: 56, alignment: .leading)
        .padding(.vertical, S.xs)
    }

    private var controls: some View {
        let route = ride.stop != nil && ride.navigate != nil
        return HStack(spacing: S.xs) {
            if route {
                control("End route", "xmark.octagon.fill", route, P.critical) {
                    ride.finishRecording(in: context.container, completed: false)
                    ride.navigate?(.end)
                    exit()
                }
            }
            control("Recenter", "location.fill", ride.showPosition, P.powerDraw) { recenter += 1 }
            if route && ride.hasNext {
                control("Next stop", "forward.end.fill", route && ride.hasNext, P.textPrimary) {
                    ride.navigate?(.next)
                }
            }
        }
        .padding(.horizontal, S.sm)
    }

    private func control(_ title: String, _ icon: String, _ enabled: Bool,
                         _ tint: Color, source: DataProvenance? = nil, action: @escaping () -> Void) -> some View {
        let allowed = enabled && !ride.data.moving
        return Button {
            guard !ride.data.moving else { return }
            action()
        } label: {
            VStack(spacing: S.xs) {
                Image(systemName: icon).font(F.reading).foregroundStyle(allowed ? tint : P.stale)
                Text(title).font(F.pill).lineLimit(1).minimumScaleFactor(DesignSystem.HUD.guidanceFit)
                if let source { Text(source.hudLabel).font(F.pill).foregroundStyle(source.tint).lineLimit(1) }
            }
            .gloveTapTarget().frame(maxWidth: .infinity)
            .background(P.surface1, in: RoundedRectangle(cornerRadius: M.controlRadius))
            .contentShape(Rectangle())
        }
        .disabled(!allowed).accessibilityLabel(title)
    }
}

private struct CockpitMap: View {
    private typealias S = DesignSystem.Spacing
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    let ride: CockpitRide
    let recenter: Int
    @State private var inset: CGFloat = 0

    var body: some View {
        ZStack(alignment: .bottom) {
            RideMap(camera: ride.trackingCamera,
                    tracking: !ride.camera.provenance.isStale,
                    layers: ride.stop?.layers ?? .init(),
                    interactive: !ride.data.moving, riding: true, recenter: recenter,
                    bottomInset: ride.stop == nil ? 0 : inset,
                    showPosition: ride.showPosition, useGoogle: ride.stop != nil && !ride.nativeRoute)
                .allowsHitTesting(!ride.data.moving)
            if let stop = ride.stop {
                trip(stop).padding(S.xs).allowsHitTesting(false)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { inset = $0 }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @AppStorage("controls.metric") private var metric = false

    private func trip(_ stop: CockpitStop) -> some View {
        let buffer = stop.bufferMinutes
        return VStack(spacing: S.xs) {
            HStack(spacing: S.xs) {
                metric("ETA", stop.eta) { $0.formatted(date: .omitted, time: .shortened) }
                metric("Leg", stop.leg.distanceMiles.map { metric ? $0 * 1.609344 : $0 }) {
                    $0.formatted(.number.precision(.fractionLength(1...2))) + (metric ? " km" : " mi")
                }
                if stop.arrivalPercent.value != nil { metric("Arrival", stop.arrivalPercent, prominent: true, percent) }
                if stop.roundTrip && stop.finalPercent.value != nil { metric("Return", stop.finalPercent, percent) }
            }
            HStack(spacing: S.sm) {
                if buffer.value != nil {
                    Text(buffer.value.map {
                        $0 == 0 ? "On time" : ($0 > 0 ? "+\($0) min early" : "\($0.magnitude) min late")
                    } ?? "Buffer —")
                    .foregroundStyle(buffer.provenance.isStale || buffer.value == nil
                                     ? P.staleText : ((buffer.value ?? 0) < 0 ? P.critical : P.regen))
                    Text(buffer.provenance.hudLabel).font(F.pill).foregroundStyle(buffer.provenance.tint)
                }
                if let tracker = ride.liveTracker, tracker.recalibration.completedSegments > 0,
                   let wh = tracker.recalibration.measuredWhUsed.live {
                    Text("Live · \(wh, format: .number.precision(.fractionLength(1))) Wh (\(tracker.recalibration.completedSegments * 200)m)")
                        .font(F.pill).foregroundStyle(P.powerDrawAccent)
                }
            }
        }
        .lineLimit(1).minimumScaleFactor(DesignSystem.HUD.guidanceFit)
        .padding(S.sm).background(P.surface1, in: RoundedRectangle(cornerRadius: DesignSystem.Metrics.cardRadius))
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0))) + "%"
    }

    private func metric<T>(_ label: String, _ reading: ProvenancedValue<T>, prominent: Bool = false,
                           _ format: (T) -> String) -> some View {
        VStack(spacing: 0) {
            Text(label).font(F.pill).foregroundStyle(P.textSecondary)
            Text(reading.value.map(format) ?? "—").font(prominent ? F.reading : F.detail)
                .monospacedDigit().foregroundStyle(reading.provenance.isStale ? P.staleText : P.textPrimary)
            Text(reading.provenance.hudLabel).font(F.pill).foregroundStyle(reading.provenance.tint)
        }
        .frame(maxWidth: .infinity).accessibilityElement(children: .combine)
    }
}
