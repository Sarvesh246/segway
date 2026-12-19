import SwiftUI

struct CockpitTopBanner: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics
    private typealias F = DesignSystem.Typography

    let ride: CockpitRide
    let locationDenied: Bool
    let metric: Bool
    let exit: () -> Void

    var body: some View {
        HStack(spacing: S.sm) {
            if let stop = ride.stop {
                let turn = stop.leg.turn
                Image(systemName: stop.walking ? "figure.walk" : turn.value?.symbol ?? "scooter")
                    .font(F.instrument)
                    .foregroundStyle(stop.walking ? P.regen : P.powerDraw)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: S.xs) {
                        if let miles = stop.leg.distanceMiles.value {
                            let val = metric ? miles * 1.609344 : miles
                            Text("\(val, format: .number.precision(.fractionLength(1))) \(metric ? "km" : "mi")")
                                .font(F.pill.bold())
                                .foregroundStyle(P.powerDrawAccent)
                        }
                        Text(stop.walking ? "Walk · \(stop.destination)" :
                                (stop.rack.isRack ? "Rack · \(stop.rack.title)" : stop.destination))
                            .font(F.pill)
                            .foregroundStyle(stop.walking ? P.regen : P.textSecondary)
                            .lineLimit(1)
                    }
                    Text(turn.value?.instruction ?? (ride.showPosition ? "Follow the route" : "Waiting for GPS…"))
                        .font(F.reading)
                        .foregroundStyle(turn.provenance.isStale ? P.staleText : P.textPrimary)
                        .lineLimit(2)
                        .minimumScaleFactor(DesignSystem.HUD.guidanceFit)
                }
            } else {
                Image(systemName: "scooter").font(F.reading).foregroundStyle(P.powerDrawAccent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Free Ride").font(F.reading)
                    Text(ride.showPosition ? (ride.data.connected ? "E3 Pro connected" : "Phone-only map") : (locationDenied ? "Location off" : "Waiting for GPS…"))
                        .font(F.pill).foregroundStyle(P.textSecondary)
                }
            }
            Spacer(minLength: 0)
            if !ride.data.moving {
                Button {
                    guard !ride.data.moving else { return }
                    exit()
                } label: {
                    Image(systemName: "chevron.down")
                        .gloveTapTarget()
                        .background(P.surface2, in: M.capsule)
                }
                .accessibilityLabel("Exit cockpit")
            }
        }
        .padding(.horizontal, S.md).padding(.vertical, S.sm)
        .background(P.surface1.opacity(0.94), in: RoundedRectangle(cornerRadius: M.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: M.cardRadius, style: .continuous)
                .strokeBorder(P.hairline, lineWidth: M.hairlineWidth)
        )
        .overlay(alignment: .bottomLeading) {
            if locationDenied && !ride.data.moving {
                MapSources(camera: ride.camera.provenance, segments: ride.stop?.leg.segments ?? [], locationDenied: true)
                    .offset(y: 36)
            }
        }
    }
}

struct CockpitTelemetryCluster: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics
    private typealias F = DesignSystem.Typography

    let ride: CockpitRide
    let metric: Bool
    @Environment(\.verticalSizeClass) private var verticalSize

    var body: some View {
        let speed = ride.data.telemetry.speedMPH.displayed(connected: ride.data.connected)
        let displayedSpeed = speed.map { metric ? $0 * 1.609344 : $0 }
        let charge = ride.data.telemetry.stateOfChargePercent.displayed(connected: ride.data.connected)

        VStack(alignment: .leading, spacing: S.xs) {
            HStack(alignment: .firstTextBaseline, spacing: S.xs) {
                Text(displayedSpeed.live.map { $0.formatted(.number.precision(.fractionLength($0 > 0 && $0 < 1 ? 1 : 0))) } ?? "—")
                    .font(displayedSpeed.live == nil ? F.instrument
                          : verticalSize == .compact ? DesignSystem.HUD.compactSpeed : DesignSystem.HUD.speed)
                    .minimumScaleFactor(DesignSystem.HUD.fit)
                    .lineLimit(1)
                    .foregroundStyle(speed.provenance.isStale ? P.staleText : P.textPrimary)
                    .contentTransition(.numericText())
                    .animation(DesignSystem.Motion.numeric, value: displayedSpeed.live.map { Int(($0 * 10).rounded()) })
                Text(metric ? "KM/H" : "MPH")
                    .font(F.pill).foregroundStyle(P.textSecondary)
                if let soc = charge.live {
                    Text("· \(soc, format: .number.precision(.fractionLength(0)))%")
                        .font(F.detail).monospacedDigit()
                        .foregroundStyle(ride.data.reserve.value.map { soc <= $0 } == true ? P.critical : P.regen)
                        .contentTransition(.numericText())
                        .animation(DesignSystem.Motion.numeric, value: Int(soc.rounded()))
                }
            }
            if ride.data.connected && speed.live == nil {
                Text("Waiting for speed…").font(F.pill).foregroundStyle(P.caution)
            } else if charge.provenance.isStale {
                Text(charge.provenance.relativeStaleLabel()).font(F.pill).foregroundStyle(P.staleText)
            }
            statusBadges
            if let watts = ride.watts.live {
                HStack(spacing: S.sm) {
                    CompactPowerBar(watts: ride.watts)
                    Text("\(watts, format: .number.precision(.fractionLength(0))) W")
                        .font(F.pill).foregroundStyle(P.textSecondary)
                }
            }
            if let stop = ride.stop {
                stopPills(stop)
            }
        }
        .padding(S.md)
        .background(P.surface1.opacity(0.94), in: RoundedRectangle(cornerRadius: M.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: M.cardRadius, style: .continuous)
                .strokeBorder(P.hairline, lineWidth: M.hairlineWidth)
        )
        .monospacedDigit()
    }

    @ViewBuilder private var statusBadges: some View {
        let mode = ride.data.telemetry.modeLabel.displayed(connected: ride.data.connected)
        let heat = ride.thermal.live
        if mode.value != nil || ride.offRoute || (heat != nil && heat != .normal) {
            HStack(spacing: S.xs) {
                if let name = mode.value {
                    badge(name, mode.provenance.isStale ? P.staleText : P.textPrimary)
                }
                if ride.offRoute { badge("Off route", P.caution) }
                if let heat, heat != .normal { badge(heat == .hot ? "Hot" : "Warm", heat == .hot ? P.critical : P.caution) }
            }
        }
        if ride.offRoute, let reroute = ride.requestReroute, !ride.data.moving {
            Button { reroute() } label: {
                Label("Reroute", systemImage: "arrow.triangle.2.circlepath")
                    .font(F.detail).foregroundStyle(P.powerDrawAccent).gloveTapTarget()
            }
        }
    }

    private func badge(_ text: String, _ tint: Color) -> some View {
        Text(text).font(F.pill).foregroundStyle(tint)
            .padding(.horizontal, S.sm).padding(.vertical, S.xs)
            .background(P.surface2, in: M.capsule)
    }

    @ViewBuilder private func stopPills(_ stop: CockpitStop) -> some View {
        if let eta = stop.eta.value {
            Text("ETA \(eta.formatted(date: .omitted, time: .shortened))")
                .font(F.detail)
                .foregroundStyle(stop.eta.provenance.isStale ? P.staleText : P.textPrimary)
        }
        HStack(spacing: S.xs) {
            if let arrival = stop.arrivalPercent.value {
                Text("Arrive \(arrival, format: .number.precision(.fractionLength(0)))%")
                    .foregroundStyle(P.powerDrawAccent)
                    .contentTransition(.numericText())
                    .animation(DesignSystem.Motion.numeric, value: Int(arrival.rounded()))
            }
            if stop.roundTrip, let ret = stop.finalPercent.value {
                Text("· Home \(ret, format: .number.precision(.fractionLength(0)))%")
                    .foregroundStyle(P.regen)
                    .contentTransition(.numericText())
                    .animation(DesignSystem.Motion.numeric, value: Int(ret.rounded()))
            }
            if let buf = stop.bufferMinutes.value {
                Text(buf == 0 ? "· On time" : (buf > 0 ? "· +\(buf)m" : "· \(buf)m"))
                    .foregroundStyle(buf < 0 ? P.critical : P.textSecondary)
                    .contentTransition(.numericText())
            }
        }
        .font(F.pill)
        .lineLimit(1)
    }
}

private struct CompactPowerBar: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias H = DesignSystem.HUD
    let watts: ProvenancedValue<Double>

    var body: some View {
        let value = watts.value.flatMap { $0.isFinite ? $0 : nil }
        let draw = (value ?? 0) >= 0
        let color = watts.provenance.isStale ? P.staleText : (draw ? P.powerDraw : P.regen)
        GeometryReader { proxy in
            let half = proxy.size.width / 2
            let width = half * CGFloat(min(abs(value ?? 0) / H.gaugeLimitWatts, 1))
            ZStack {
                DesignSystem.Metrics.capsule.fill(P.surface2)
                Rectangle().fill(color).frame(width: width).offset(x: (draw ? width : -width) / 2)
                Rectangle().fill(P.textPrimary).frame(width: H.centerWidth)
            }
            .clipShape(DesignSystem.Metrics.capsule)
        }
        .frame(width: 132, height: S.sm)
        .accessibilityElement()
        .accessibilityLabel(draw ? "Power draw" : "Regenerating")
        .accessibilityValue(value.map { "\(Int(abs($0).rounded())) watts" } ?? "Unavailable")
    }
}

struct CockpitActionCluster: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    let ride: CockpitRide
    let onRecenter: () -> Void
    let onEndRoute: () -> Void
    let onNextStop: () -> Void
    @AppStorage("nav.audio.mode") private var audioModeRaw = VoiceGuidanceMode.full.rawValue
    @Environment(\.verticalSizeClass) private var verticalSize

    private var audioMode: VoiceGuidanceMode {
        VoiceGuidanceMode(rawValue: audioModeRaw) ?? .full
    }

    var body: some View {
        let route = ride.stop != nil && ride.navigate != nil
        // Landscape has no room for one tall column of five 56 pt buttons.
        if verticalSize == .compact {
            HStack(alignment: .bottom, spacing: S.sm) {
                VStack(spacing: S.sm) { voiceButtons(route) }
                VStack(spacing: S.sm) { routeButtons(route) }
            }
        } else {
            VStack(spacing: S.sm) {
                voiceButtons(route)
                routeButtons(route)
            }
        }
    }

    @ViewBuilder private func voiceButtons(_ route: Bool) -> some View {
            if route {
            floatingButton(
                icon: audioMode.icon,
                tint: audioMode == .muted ? P.caution : P.powerDrawAccent,
                label: "Voice guidance: \(audioMode.label)",
                enabled: true
            ) {
                let next: VoiceGuidanceMode = switch audioMode {
                case .full: .alertsOnly
                case .alertsOnly: .muted
                case .muted: .full
                }
                audioModeRaw = next.rawValue
                if next == .muted { ride.speechCoordinator.cancelCurrentSpeech() }
            }
            if audioMode != .muted {
                floatingButton(icon: "arrow.counterclockwise", tint: P.textPrimary,
                               label: "Repeat instruction", enabled: true) {
                    ride.speechCoordinator.repeatCurrentInstruction()
                }
            }
        }
    }

    @ViewBuilder private func routeButtons(_ route: Bool) -> some View {
            floatingButton(icon: "location.fill", tint: ride.cameraController.isAutoFollowing ? P.textPrimary : P.powerDrawAccent,
                       label: "Recenter", enabled: ride.showPosition, action: onRecenter)
        if route && ride.hasNext {
            floatingButton(icon: "forward.end.fill", tint: P.textPrimary,
                           label: "Next stop", enabled: !ride.data.moving, action: onNextStop)
        }
        if route {
            floatingButton(icon: "xmark.octagon.fill", tint: P.critical,
                           label: "End route", enabled: !ride.data.moving, action: onEndRoute)
        }
    }

    private func floatingButton(icon: String, tint: Color, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(DesignSystem.Typography.reading)
                .foregroundStyle(enabled ? tint : P.stale)
                .gloveTapTarget()
                .background(P.surface1.opacity(0.94), in: Circle())
                .overlay(Circle().strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
        }
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}
