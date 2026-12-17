import SwiftUI
import UIKit

struct CockpitHUDView: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics
    private typealias F = DesignSystem.Typography
    let ride: CockpitRide
    var exit: () -> Void
    @State private var recenter = 0
    @State private var tracker: LiveTripTracker?

    var body: some View {
        GeometryReader { bounds in
            let wide = bounds.size.width > bounds.size.height
            let maps = GoogleMapBridgeView.configured
            VStack(spacing: S.sm) {
                banner
                if !maps && ride.stop == nil && ride.data.telemetry.speedMPH.value == nil {
                    CockpitStandby(ride: ride, wide: wide, exit: exit)
                } else if wide && maps {
                    HStack(spacing: S.sm) {
                        CockpitInstruments(ride: ride, expanded: true)
                            .frame(width: bounds.size.width * DesignSystem.HUD.stripFraction)
                        navigationMap
                    }
                } else {
                    CockpitInstruments(ride: ride, expanded: !maps && !wide && ride.stop == nil)
                    if maps || ride.stop != nil { navigationMap }
                }
                if !ride.data.moving && (ride.stop != nil || ride.headlight != nil || maps) { controls }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, S.md).padding(.bottom, S.sm)
        }
        .foregroundStyle(P.textPrimary).font(F.detail).monospacedDigit()
        .background(P.canvas.ignoresSafeArea()).buttonStyle(.plain)
        .onAppear { syncTracker() }
        .onChange(of: ride.stop != nil) { _, _ in syncTracker() }
        .onDisappear {
            if ride.stop == nil { tracker?.stopTracking() }
        }
    }

    private var navigationMap: some View {
        CockpitMap(ride: ride, recenter: recenter)
            .clipShape(RoundedRectangle(cornerRadius: M.cardRadius))
            .overlay(alignment: .topLeading) {
                MapSources(camera: ride.camera.provenance, segments: ride.stop?.leg.segments ?? [])
                    .padding(S.sm)
            }
    }

    private func syncTracker() {
        let active = tracker ?? ride.liveTracker ?? LiveTripTracker(ride: ride)
        tracker = active
        ride.liveTracker = active
        if ride.stop != nil || GoogleMapBridgeView.configured {
            if !active.isTracking { active.startTracking() }
        } else if active.isTracking { active.stopTracking() }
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
                    Text(turn.value?.instruction ?? "Awaiting directions").font(F.reading)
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
        .lineLimit(2).minimumScaleFactor(DesignSystem.HUD.fit)
        .padding(.vertical, S.xs)
    }

    private var controls: some View {
        let light = ride.headlight
        let lightReading = ride.data.telemetry.isHeadlightOn.displayed(connected: ride.data.connected)
        let route = ride.stop != nil && ride.navigate != nil
        return HStack(spacing: S.xs) {
            if route { control("End route", "xmark.octagon.fill", route, P.critical) { ride.navigate?(.end) } }
            if light != nil {
                control("Headlight", "headlight.high.beam", ride.data.stopped && light != nil && ride.send != nil,
                        light == true ? P.powerDrawAccent : P.textPrimary,
                        source: lightReading.provenance) {
                    if ride.data.stopped, let current = ride.headlight { ride.send?(.headlight(!current)) }
                }
                .accessibilityValue(lightReading.value.map {
                    ($0 ? "On" : "Off") + " · " + lightReading.provenance.hudLabel
                } ?? lightReading.provenance.hudLabel)
            }
            if GoogleMapBridgeView.configured {
                control("Recenter", "location.fill", ride.showPosition, P.powerDraw) { recenter += 1 }
            }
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
                Text(title).font(F.pill).lineLimit(1).minimumScaleFactor(DesignSystem.HUD.fit)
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
            GoogleMapBridgeView(camera: ride.trackingCamera,
                                tracking: !ride.camera.provenance.isStale,
                                layers: ride.stop?.layers ?? .init(),
                                interactive: !ride.data.moving, riding: true, recenter: recenter,
                                bottomInset: ride.stop == nil ? 0 : inset,
                                showPosition: ride.showPosition)
                .allowsHitTesting(!ride.data.moving)
            if let stop = ride.stop {
                trip(stop).padding(S.xs).allowsHitTesting(false)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { inset = $0 }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func trip(_ stop: CockpitStop) -> some View {
        let buffer = stop.bufferMinutes
        return VStack(spacing: S.xs) {
            HStack(spacing: S.xs) {
                metric("ETA", stop.eta) { $0.formatted(date: .omitted, time: .shortened) }
                metric("Distance", stop.leg.distanceMiles) {
                    $0.formatted(.number.precision(.fractionLength(1...2))) + " mi"
                }
                metric("Arrival", stop.arrivalPercent, percent)
                metric(stop.roundTrip ? "Return" : "Final", stop.finalPercent, percent)
            }
            HStack(spacing: S.sm) {
                Text(buffer.value.map {
                    $0 == 0 ? "On time" : ($0 > 0 ? "+\($0) min early" : "\($0.magnitude) min late")
                } ?? "Buffer —")
                .foregroundStyle(buffer.provenance.isStale || buffer.value == nil
                                 ? P.staleText : ((buffer.value ?? 0) < 0 ? P.critical : P.regen))
                Text(buffer.provenance.hudLabel).font(F.pill).foregroundStyle(buffer.provenance.tint)
                if let tracker = ride.liveTracker, tracker.recalibration.completedSegments > 0,
                   let wh = tracker.recalibration.measuredWhUsed.live {
                    Text("· \(wh, format: .number.precision(.fractionLength(1))) Wh (\(tracker.recalibration.completedSegments * 200)m)")
                        .font(F.pill).foregroundStyle(P.powerDrawAccent)
                }
            }
        }
        .lineLimit(1).minimumScaleFactor(DesignSystem.HUD.fit)
        .padding(S.sm).background(P.surface1, in: RoundedRectangle(cornerRadius: DesignSystem.Metrics.cardRadius))
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0))) + "%"
    }

    private func metric<T>(_ label: String, _ reading: ProvenancedValue<T>,
                           _ format: (T) -> String) -> some View {
        VStack(spacing: 0) {
            Text(label).font(F.pill).foregroundStyle(P.textSecondary)
            Text(reading.value.map(format) ?? "—").font(F.detail)
            Text(reading.provenance.hudLabel).font(F.pill).foregroundStyle(reading.provenance.tint)
        }
        .frame(maxWidth: .infinity).accessibilityElement(children: .combine)
    }
}
