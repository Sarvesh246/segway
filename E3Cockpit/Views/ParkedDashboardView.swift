import SwiftUI

struct ParkedDashboardView: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    var data = ParkedSnapshot()
    /// The host owns navigation and dispatches confirmed writes through ScooterBLEActor.
    var send: ((ParkedAction) -> Void)?
    var openPlanner: (() -> Void)?
    var openDrawer: ((ParkedAction.Drawer) -> Void)?
    var openCopilot: (() -> Void)?
    var proximity: ProximityManager? = nil
    var onAttachRackPhoto: ((Data) -> Void)? = nil
    var openCockpit: (() -> Void)?
    var connecting = false
    var connectionMessage: String?
    var controlMessage: String? = nil
    var controlMessageIsError = false
    var busy = false
    var navigating = false
    @AppStorage("home.left") private var swipeCockpit = true
    @AppStorage("home.right") private var swipeMaps = true
    @AppStorage("home.motion") private var motion = true
    @AppStorage("controls.metric") private var metric = false
    @State private var width: CGFloat = 0
    @State private var taps = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var size
    private var t: ScooterTelemetry { data.telemetry }
    private var soc: ProvenancedValue<Double> { t.stateOfChargePercent.displayed(connected: data.connected) }
    private var awake: Bool? { data.connected ? t.isScooterAwake.live : nil }
    private var animation: Animation? { reduceMotion || !motion ? nil : DesignSystem.Motion.disclosure }

    var body: some View {
        ScrollView {
            VStack(spacing: S.md) {
                ParkedStatus(data: data, send: send, proximity: proximity, onAttachRackPhoto: onAttachRackPhoto,
                             connecting: connecting, connectionMessage: connectionMessage)
                hero
                if data.connected {
                    controls
                    ZStack(alignment: .leading) {
                        Text("Checking scooter…").font(F.pill).hidden().accessibilityHidden(true)
                        if busy {
                            ProgressView("Checking scooter…").font(F.pill)
                        } else if let controlMessage {
                            Text(controlMessage).font(F.pill).foregroundStyle(controlMessageIsError ? P.caution : P.regen)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, S.sm)
                }
                destinations
                ForEach(data.cards, id: \.self) {
                    ParkedContextualCard(card: $0, data: data, send: send, openDrawer: openDrawer)
                }
            }
            .padding(.horizontal, S.lg).padding(.bottom, S.lg)
            .animation(animation, value: awake)
            .animation(animation, value: busy)
        }
        .scrollIndicators(.hidden)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .simultaneousGesture(DragGesture(minimumDistance: S.xl).onEnded { drag in
            guard !data.moving, !busy, width > 0 else { return }
            let dx = drag.translation.width
            guard abs(dx) > M.minimumTouchTarget, abs(dx) > 2 * abs(drag.translation.height) else { return }
            if swipeCockpit && drag.startLocation.x < DesignSystem.Dashboard.edgeZone && dx > 0 {
                openCockpit?()
            } else if swipeMaps && drag.startLocation.x > width - DesignSystem.Dashboard.edgeZone && dx < 0 {
                showMap()
            }
        })
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: S.md) {
                Button { openCockpit?() } label: {
                    Label(navigating ? "Resume route" : "Cockpit", systemImage: navigating ? "location.fill" : "speedometer")
                        .frame(maxWidth: .infinity).gloveTapTarget()
                        .foregroundStyle(P.canvas).background(P.powerDraw, in: M.capsule)
                }.disabled(openCockpit == nil)
                orb
            }
            .padding(.horizontal, S.lg).padding(.vertical, S.sm)
            .background(P.canvas)
        }
        .font(F.detail).monospacedDigit().foregroundStyle(P.textPrimary)
        .buttonStyle(.plain).background(P.canvas.ignoresSafeArea())
        .cockpitHaptic(DesignSystem.Haptics.confirmation, trigger: taps)
    }

    private var hero: some View {
        ZStack {
            Image(t.isHeadlightOn.live == true && data.connected ? "e3pro_headlight" : "e3pro_base")
                .resizable().scaledToFit()
            if data.connected, let rgb = t.underglow.live {
                // Compare with the unlit base so RGB affects the ground independently of the beam.
                ZStack {
                    Image("e3pro_base").resizable().scaledToFit()
                    Image("e3pro_underglow").resizable().scaledToFit().blendMode(.difference)
                }
                .compositingGroup().colorMultiply(P.underglow(rgb)).blendMode(.plusLighter)
            }
        }
        .compositingGroup()
        .opacity(awake == false ? 0.72 : 1)
        .frame(height: DesignSystem.Dashboard.scooterHeight)
        .scaleEffect(1.09)
        .mask(RadialGradient(colors: [P.textPrimary, P.textPrimary, DesignSystem.Dashboard.transparent],
                             center: .center, startRadius: 0, endRadius: DesignSystem.Dashboard.scooterHeight * 0.57))
        .accessibilityHidden(true)
        .frame(maxWidth: .infinity)
        .background {
            RadialGradient(colors: [P.surface2.opacity(0.52), DesignSystem.Dashboard.transparent],
                           center: .center, startRadius: 0, endRadius: DesignSystem.Dashboard.scooterHeight * 0.65)
                .mask(Ellipse().fill(.linearGradient(colors: [DesignSystem.Dashboard.transparent, P.textPrimary,
                                                               DesignSystem.Dashboard.transparent],
                                                     startPoint: .top, endPoint: .bottom)))
        }
        .overlay(alignment: .topLeading) {
            if let level = soc.value, !size.isAccessibilitySize {
                Button { openDrawer?(.battery) } label: {
                    VStack(alignment: .leading, spacing: S.xs) {
                        Image(systemName: data.activeCharge == nil ? "battery.\(Int((level / 25).rounded()) * 25)percent" : "battery.100percent.bolt")
                            .foregroundStyle(soc.live == nil ? P.stale : P.regen)
                        Text("\(level, format: .number.precision(.fractionLength(0)))%").font(F.reading)
                            .foregroundStyle(soc.provenance.tint)
                        Text(soc.provenance.hudLabel).font(F.pill).foregroundStyle(soc.provenance.isStale ? P.staleText : P.textSecondary)
                    }.gloveTapTarget()
                }.accessibilityLabel("Battery, \(Int(level)) percent, \(soc.provenance.hudLabel)")
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if awake == true, t.ambient.enabled.live == true, !size.isAccessibilitySize {
                let effect = t.rideMode.live.flatMap { t.ambient.effect(for: $0).live }
                Label(effect?.label ?? "Deck on", systemImage: "sparkles")
                    .font(F.pill).foregroundStyle(P.powerDrawAccent)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var controls: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: S.xs),
                                 count: size.isAccessibilitySize ? 2 : 4), spacing: S.sm) {
            control(t.isLocked.live == true ? "Unlock" : "Lock",
                    t.isLocked.live == true ? "lock.fill" : "lock.open") {
                if let locked = t.isLocked.live { send?(.lock(!locked)) }
            }.disabled(t.isLocked.live == nil)
            control(awake.map { $0 ? "Turn off" : "Turn on" } ?? "Checking", "power",
                    awake == false ? P.regen : P.textPrimary) {
                if let awake { send?(awake ? .powerOff : .wake) }
            }.disabled(awake == nil)
            modeControl.disabled(awake != true)
            control("Deck lights", "sparkles", t.ambient.enabled.live == true ? P.regen : P.textPrimary) {
                if let enabled = t.ambient.enabled.live { send?(.deckLights(!enabled)) }
            }
            .disabled(awake != true || t.ambient.enabled.live == nil)
            .accessibilityValue(t.ambient.enabled.live.map { $0 ? "On" : "Off" } ?? "Unavailable")
        }
        .disabled(data.moving || send == nil || busy)
    }

    private var modeControl: some View {
        Menu {
            ForEach([E3Gear.eco, .drive, .sport, .walk], id: \.rawValue) { gear in
                Button {
                    taps += 1
                    send?(.gear(gear))
                } label: {
                    let active = (gear == .walk && t.walkMode?.live == true) ||
                        (gear.riding != nil && t.rideMode.live == gear.riding && t.walkMode?.live != true)
                    Label(gear.displayLabel, systemImage: active ? "checkmark" : "speedometer")
                }
            }
            if let openDrawer {
                Button("All Controls & Effects…") { openDrawer(.controls) }
            }
        } label: {
            tile(t.modeLabel.live ?? "Mode", "speedometer", P.textPrimary)
        }.accessibilityLabel("Ride mode, \(t.modeLabel.live ?? "unknown")")
    }

    private func control(_ title: String, _ icon: String, _ tint: Color = P.textPrimary,
                         action: @escaping () -> Void) -> some View {
        Button {
            guard !data.moving else { return }
            taps += 1
            action()
        } label: { tile(title, icon, tint) }
    }

    private func tile(_ title: String, _ icon: String, _ tint: Color) -> some View {
        VStack(spacing: S.sm) {
            Image(systemName: icon).font(F.reading).foregroundStyle(tint)
            Text(title).font(F.pill).lineLimit(1).minimumScaleFactor(0.76)
        }.frame(maxWidth: .infinity).gloveTapTarget().padding(.vertical, S.sm)
            .background(P.surface1, in: RoundedRectangle(cornerRadius: M.controlRadius))
    }

    private func showMap() {
        if let openPlanner { openPlanner() } else { send?(.open(.planner)) }
    }

    private var destinations: some View {
        VStack(spacing: S.md) {
            Button { showMap() } label: {
                HStack(spacing: S.md) {
                    Image(systemName: "location.fill").font(F.reading).foregroundStyle(P.canvas)
                        .gloveTapTarget().background(P.powerDrawAccent, in: Circle())
                    VStack(alignment: .leading, spacing: S.xs) {
                        Text("Where to?").font(F.reading.bold())
                        Text("Maps & directions").font(F.detail).foregroundStyle(P.textSecondary)
                    }
                    Spacer()
                    Image(systemName: "arrow.up.right").foregroundStyle(P.powerDrawAccent)
                }.cockpitCard()
            }
            ParkedRangeDisclosure(data: data, metric: metric, animation: animation)
            Button { openDrawer?(.controls) } label: {
                HStack {
                    Label("Controls & lights", systemImage: "slider.horizontal.3")
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(P.textSecondary)
                }.padding(.horizontal, S.lg).gloveTapTarget()
                    .background(P.surface1, in: RoundedRectangle(cornerRadius: M.cardRadius))
            }
            HStack(spacing: S.md) {
                control("Battery & charging", "battery.75percent") { openDrawer?(.battery) }
                control("Ride history", "chart.xyaxis.line") { openDrawer?(.history) }
            }
            if let miles = t.odometerMiles.displayed(connected: data.connected).value {
                Text("Odometer · \(metric ? miles * 1.609344 : miles, format: .number.precision(.fractionLength(1))) \(metric ? "km" : "mi") · \(data.connected ? "Live" : "Last known")")
                    .font(F.pill).foregroundStyle(P.textSecondary)
            }
        }.disabled(data.moving)
    }

    private var orb: some View {
        Button {
            taps += 1
            if let openCopilot { openCopilot() } else { send?(.copilot) }
        } label: {
            Image(systemName: "waveform").font(F.reading).gloveTapTarget()
                .background(P.surface2, in: Circle())
                .overlay(Circle().strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
        }.accessibilityLabel("Copilot").disabled(data.moving || (openCopilot == nil && send == nil))
    }
}
