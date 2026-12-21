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
    var rainWindowNudge: String? = nil
    var openRadar: (() -> Void)? = nil
    var openMaintenance: (() -> Void)? = nil
    var openParkAndLock: (() -> Void)? = nil
    @AppStorage("home.left") private var swipeCockpit = true
    @AppStorage("home.right") private var swipeMaps = true
    @AppStorage("home.motion") private var motion = true
    @AppStorage("controls.metric") private var metric = false
    @State private var width: CGFloat = 0
    @State private var taps = 0
    @State private var impactTaps = 0
    @State private var activeControl: String?
    /// Assumed until the Keychain says otherwise, so paired riders never see the pairing card flash.
    @State private var hasPairing = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var size
    private var t: ScooterTelemetry { data.telemetry }
    private var soc: ProvenancedValue<Double> { t.stateOfChargePercent.displayed(connected: data.connected) }
    private var awake: Bool? { data.connected ? t.isScooterAwake.live : nil }
    private var animation: Animation? { reduceMotion || !motion ? nil : DesignSystem.Motion.snappy }
    private var needsPairing: Bool { !data.connected && !hasPairing && !connecting }

    var body: some View {
        ScrollView {
            VStack(spacing: S.md) {
                ParkedStatus(data: data, send: send, proximity: proximity, onAttachRackPhoto: onAttachRackPhoto,
                             connecting: connecting, connectionMessage: connectionMessage,
                             showsConnect: !needsPairing)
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
                if needsPairing {
                    ParkedPairingCard { send?(.connectBLE) }
                        .disabled(data.moving || send == nil)
                        .transition(.opacity)
                }
                destinations
                if let rain = rainWindowNudge {
                    HStack(alignment: .center, spacing: S.md) {
                        Image(systemName: "cloud.rain.fill")
                            .font(F.reading)
                            .foregroundStyle(P.caution)
                            .frame(width: 34, height: 34)
                            .background(P.caution.opacity(0.14), in: RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous))
                        Text(rain)
                            .font(F.detail)
                            .foregroundStyle(P.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(S.md)
                    .cardSurface(M.cardRadius)
                    .overlay(RoundedRectangle(cornerRadius: M.cardRadius, style: .continuous).strokeBorder(P.caution.opacity(0.5), lineWidth: M.hairlineWidth))
                }
                if !data.moving, (openRadar != nil || openMaintenance != nil || openParkAndLock != nil) {
                    let quickLayout = size.isAccessibilitySize
                        ? AnyLayout(VStackLayout(spacing: S.sm))
                        : AnyLayout(HStackLayout(spacing: S.sm))
                    quickLayout {
                        if let openRadar {
                            quickActionPill("Find", icon: "dot.radiowaves.left.and.right", action: openRadar)
                        }
                        if let openMaintenance {
                            quickActionPill("Tires", icon: "wrench.and.screwdriver", action: openMaintenance)
                        }
                        if let openParkAndLock {
                            quickActionPill("Park & Lock", icon: "lock.fill", action: openParkAndLock)
                        }
                    }
                }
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
        .modifier(EdgeSwipePeek(
            width: width, enabled: !data.moving && !busy,
            leading: swipeCockpit && openCockpit != nil
                ? EdgeSwipePeek.Target(title: "Cockpit", icon: "speedometer") { openCockpit?() } : nil,
            trailing: swipeMaps ? EdgeSwipePeek.Target(title: "Maps", icon: "map.fill") { showMap() } : nil
        ))
        .task(id: "\(data.connected)-\(connecting)") {
            hasPairing = (try? KeychainCredentialStore.shared.loadBLEPairing()) != nil
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: S.md) {
                Button { openCockpit?() } label: {
                    Label(navigating ? "Resume route" : "Cockpit", systemImage: navigating ? "location.fill" : "speedometer")
                        .frame(maxWidth: .infinity).gloveTapTarget()
                        .foregroundStyle(needsPairing ? P.textPrimary : P.canvas)
                        .background(needsPairing ? P.surface2 : P.powerDraw, in: M.capsule)
                }.disabled(openCockpit == nil)
                orb
            }
            .padding(.horizontal, S.lg).padding(.vertical, S.sm)
            .background(P.canvas)
            // Content fades out under the bar instead of being sliced by it.
            .overlay(alignment: .top) {
                LinearGradient(colors: [P.canvas.opacity(0), P.canvas], startPoint: .top, endPoint: .bottom)
                    .frame(height: S.xl).offset(y: -S.xl).allowsHitTesting(false)
            }
        }
        .font(F.detail).monospacedDigit().foregroundStyle(P.textPrimary)
        .buttonStyle(.cockpitPress).background(P.canvas.ignoresSafeArea())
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
            compact: data.connected || needsPairing,
            openBattery: { openDrawer?(.battery) }
        )
    }

    private var controls: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: S.xs),
                                 count: size.isAccessibilitySize ? 2 : 3), spacing: S.sm) {
            control(t.isLocked.live.map { $0 ? "Unlock" : "Lock" } ?? "Checking",
                    t.isLocked.live == true ? "lock.fill" : "lock.open",
                    t.isLocked.live == true ? P.powerDrawAccent : P.textPrimary,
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
        .cardSurface(M.controlRadius, fill: active ? P.surface2.opacity(0.6) : P.surface1)
        .overlay(
            RoundedRectangle(cornerRadius: M.controlRadius)
                .strokeBorder(active ? P.powerDrawAccent.opacity(0.45) : .clear, lineWidth: M.hairlineWidth)
        )
        .animation(animation, value: active)
    }

    private func quickActionPill(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            taps += 1
            action()
        } label: {
            HStack(spacing: S.xs + 2) {
                Image(systemName: icon)
                    .font(F.pill)
                    .foregroundStyle(P.powerDrawAccent)
                Text(title)
                    .font(F.pill.bold())
                    .foregroundStyle(P.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, S.sm)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(P.surface1, in: M.capsule)
            .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
            .contentShape(M.capsule)
        }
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
                    VStack(alignment: .leading, spacing: S.xs) {
                        Text("Where to?").font(F.reading.bold())
                        Text("Maps & directions").font(F.detail).foregroundStyle(P.textSecondary)
                    }
                    Spacer()
                    Image(systemName: "arrow.up.right").foregroundStyle(P.powerDrawAccent)
                }.padding(S.md).cardSurface()
            }
            ParkedRangeDisclosure(data: data, metric: metric, animation: animation)
            let layout = size.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: S.sm)) : AnyLayout(HStackLayout(spacing: S.sm))
            layout {
                control("Controls & lights", "slider.horizontal.3") { openDrawer?(.controls) }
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
