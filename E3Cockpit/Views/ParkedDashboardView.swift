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
    /// Goes straight to destination search from "Where to?".
    var openSearch: (() -> Void)?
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
    @State private var impactTaps = 0
    @State private var activeControl: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var size
    private var t: ScooterTelemetry { data.telemetry }
    private var soc: ProvenancedValue<Double> { t.stateOfChargePercent.displayed(connected: data.connected) }
    private var awake: Bool? { data.connected ? t.isScooterAwake.live : nil }
    private var animation: Animation? { reduceMotion || !motion ? nil : DesignSystem.Motion.snappy }

    var body: some View {
        ScrollView {
            VStack(spacing: S.md) {
                ParkedStatus(data: data, send: send, proximity: proximity, onAttachRackPhoto: onAttachRackPhoto,
                             connecting: connecting, connectionMessage: connectionMessage)
                if size.isAccessibilitySize, soc.value != nil {
                    Button { openDrawer?(.battery) } label: {
                        TelemetryReadout(reading: soc) { Text("Battery \($0, format: .number.precision(.fractionLength(0)))%") }
                            .gloveTapTarget()
                    }
                }
                hero
                if data.connected {
                    controls
                        .transition(.opacity.combined(with: .scale(scale: 0.98)))
                }
                destinations
                ForEach(data.cards, id: \.self) {
                    ParkedContextualCard(card: $0, data: data, send: send, openDrawer: openDrawer)
                        .transition(.opacity.combined(with: .scale(scale: 0.98)))
                }
            }
            .padding(.horizontal, S.lg).padding(.bottom, S.lg)
            .animation(animation, value: data.connected)
            .animation(animation, value: awake)
            .animation(animation, value: busy)
            .animation(animation, value: data.cards)
        }
        .onChange(of: busy) { _, isBusy in
            if !isBusy { activeControl = nil }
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
        .cockpitHaptic(DesignSystem.Haptics.selection, trigger: taps)
        .cockpitHaptic(DesignSystem.Haptics.impact, trigger: impactTaps)
    }

    private var hero: some View {
        ParkedScooterHero(
            data: data,
            width: width,
            reduceMotion: reduceMotion,
            motionEnabled: motion,
            isAccessibilitySize: size.isAccessibilitySize,
            openBattery: { openDrawer?(.battery) }
        )
    }

    private var controls: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: S.xs),
                                 count: size.isAccessibilitySize ? 2 : 3), spacing: S.sm) {
            control(t.isLocked.live.map { $0 ? "Unlock" : "Lock" } ?? "Checking",
                    t.isLocked.live == true ? "lock.fill" : "lock.open",
                    id: "lock", heavyHaptic: true) {
                if let locked = t.isLocked.live { send?(.lock(!locked)) }
            }.disabled(t.isLocked.live == nil)
            control(awake.map { $0 ? "Turn off" : "Turn on" } ?? "Checking", "power",
                    awake == false ? P.regen : P.textPrimary,
                    id: "power", heavyHaptic: true) {
                if let awake { send?(awake ? .powerOff : .wake) }
            }.disabled(awake == nil)
            control("Deck lights", "sparkles", t.ambient.enabled.live == true ? P.regen : P.textPrimary,
                    id: "lights") {
                if let enabled = t.ambient.enabled.live { send?(.deckLights(!enabled)) }
            }
            .disabled(awake != true || t.ambient.enabled.live == nil)
            .accessibilityValue(t.ambient.enabled.live.map { $0 ? "On" : "Off" } ?? "Unavailable")
        }
        .disabled(data.moving || send == nil || busy)
    }

    private func control(_ title: String, _ icon: String, _ tint: Color = P.textPrimary,
                         id: String? = nil, heavyHaptic: Bool = false,
                         action: @escaping () -> Void) -> some View {
        let isActive = id != nil && busy && activeControl == id
        return Button {
            guard !data.moving else { return }
            if heavyHaptic { impactTaps += 1 } else { taps += 1 }
            if let id { activeControl = id }
            action()
        } label: { tile(title, icon, tint, active: isActive) }
    }

    private func tile(_ title: String, _ icon: String, _ tint: Color, active: Bool = false) -> some View {
        VStack(spacing: S.sm) {
            ZStack {
                Image(systemName: icon)
                    .font(F.reading)
                    .foregroundStyle(tint)
                    .opacity(active ? 0 : 1)
                if active {
                    ObsidianInlineProgressRing(size: 18, tint: tint == P.textPrimary ? P.powerDrawAccent : tint)
                }
            }
            .frame(minHeight: 24)
            Text(title).font(F.pill).lineLimit(size.isAccessibilitySize ? nil : 2).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).gloveTapTarget().padding(.vertical, S.sm)
        .background(active ? P.surface2.opacity(0.6) : P.surface1, in: RoundedRectangle(cornerRadius: M.controlRadius))
        .overlay(
            RoundedRectangle(cornerRadius: M.controlRadius)
                .strokeBorder(active ? P.powerDrawAccent.opacity(0.45) : .clear, lineWidth: M.hairlineWidth)
        )
        .animation(animation, value: active)
    }

    private func showMap() {
        if let openPlanner { openPlanner() } else { send?(.open(.planner)) }
    }

    private var destinations: some View {
        VStack(spacing: S.md) {
            Button { if let openSearch { openSearch() } else { showMap() } } label: {
                HStack(spacing: S.md) {
                    Image(systemName: "location.fill").font(F.reading).foregroundStyle(P.powerDrawAccent)
                        .gloveTapTarget()
                        .background(P.surface2, in: RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous)
                                .strokeBorder(P.hairline, lineWidth: M.hairlineWidth)
                        )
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
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: S.md)) : AnyLayout(HStackLayout(spacing: S.md))
            layout {
                control("Battery & charging", "battery.75percent") { openDrawer?(.battery) }
                control("Ride history", "chart.xyaxis.line") { openDrawer?(.history) }
            }
            let distance = t.odometerMiles.displayed(connected: data.connected)
            if let miles = distance.value {
                let value = metric ? miles * 1.609344 : miles
                let suffix = distance.provenance.isStale ? " · \(distance.provenance.relativeStaleLabel())" : ""
                Text("Odometer · \(value, format: .number.precision(.fractionLength(1))) \(metric ? "km" : "mi")\(suffix)")
                    .font(F.pill)
                    .foregroundStyle(distance.provenance.isStale ? P.staleText : P.textSecondary)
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
