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
    var toggleAmbient: (() -> Void)? = nil
    var toggleTailLight: (() -> Void)? = nil
    @State private var taps = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var size
    private var t: ScooterTelemetry { data.telemetry }
    private var soc: ProvenancedValue<Double> { t.stateOfChargePercent.displayed(connected: data.connected) }
    private var isStandby: Bool { data.connected && t.isScooterAwake.live == false }
    private var effectsDetail: String {
        if t.ambient.enabled.live == true {
            return t.ambient.drive.live?.label ?? "On"
        }
        return t.ambient.enabled.live == false ? "Off" : "Lights"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: S.md) {
                hero
                ParkedStatus(data: data, send: send, proximity: proximity, onAttachRackPhoto: onAttachRackPhoto,
                             connecting: connecting, connectionMessage: connectionMessage)
                if data.connected { controls }
                ForEach(data.cards, id: \.self) {
                    ParkedContextualCard(card: $0, data: data, send: send, openDrawer: openDrawer)
                }
                drawers
            }
            .padding(S.lg)
        }
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: S.md) {
                Button { openCockpit?() } label: {
                    Label("Cockpit", systemImage: "speedometer")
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
        VStack(spacing: S.xs) {
            HStack {
                Text("Segway E3 Pro").font(F.reading)
                Spacer()
                if isStandby {
                    Text("Standby").font(F.pill).foregroundStyle(P.caution)
                        .padding(.horizontal, S.sm).padding(.vertical, S.xs)
                        .background(P.surface2, in: M.capsule)
                } else if soc.value != nil {
                    ProvenancePill(source: soc.provenance)
                } else {
                    Text(data.connected ? "Connected" : "Offline").font(F.pill).foregroundStyle(P.textSecondary)
                }
            }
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
            .compositingGroup().frame(height: DesignSystem.Dashboard.heroHeight)
            .accessibilityHidden(true)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottomLeading) {
                if let locked = t.isLocked.value {
                    Label(locked ? "Locked" : "Unlocked", systemImage: locked ? "lock.fill" : "lock.open")
                        .font(F.pill)
                        .foregroundStyle(data.connected ? P.textPrimary : P.staleText)
                        .padding(.horizontal, S.sm).padding(.vertical, S.xs)
                        .background(P.surface2, in: M.capsule)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let charge = data.activeCharge {
                    Image(systemName: "bolt.fill").foregroundStyle(P.regen)
                        .symbolEffect(.pulse, isActive: !reduceMotion).accessibilityLabel("Charging")
                        .provenancePill(for: charge.pluggedIn)
                }
            }
        }
        .padding(S.md).background(P.canvas)
        .overlay(RoundedRectangle(cornerRadius: M.cardRadius).strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
    }

    private var controls: some View {
        Group {
            if isStandby {
                Button {
                    taps += 1
                    send?(.wake)
                } label: {
                    Label("Turn On Scooter", systemImage: "power")
                        .font(F.detail)
                        .frame(maxWidth: .infinity).gloveTapTarget()
                        .foregroundStyle(P.canvas)
                        .background(P.powerDraw, in: RoundedRectangle(cornerRadius: M.controlRadius))
                }
                .disabled(send == nil)
            } else {
                let count = size.isAccessibilitySize ? 2 : 4
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: S.xs), count: count)) {
                    modeControl
                    control(t.isLocked.live == true ? "Unlock" : "Lock",
                            t.isLocked.live == true ? "lock.fill" : "lock.open",
                            t.isLocked.live == true ? "Locked" : (t.isLocked.live == false ? "Unlocked" : "Tap")) {
                        send?(.lock(!(t.isLocked.live ?? false)))
                    }
                    control("Lights", t.ambient.enabled.live == true ? "sparkles" : "lightbulb", effectsDetail) {
                        if let toggleAmbient { toggleAmbient() }
                        else if let openDrawer { openDrawer(.controls) }
                        else { send?(.open(.controls)) }
                    }
                    control("Tail", "light.max",
                            t.tailLightMode.live?.label ?? "Controls") {
                        if let toggleTailLight { toggleTailLight() }
                        else if let openDrawer { openDrawer(.controls) }
                        else { send?(.open(.controls)) }
                    }
                }
                .disabled(!data.stopped || send == nil)
            }
        }
    }

    private var modeControl: some View {
        Menu {
            ForEach(RideMode.allCases, id: \.self) { mode in
                Button {
                    taps += 1
                    send?(.mode(mode))
                } label: {
                    Label(mode.rawValue.capitalized,
                          systemImage: t.rideMode.live == mode ? "checkmark" : "speedometer")
                }
            }
            if let openDrawer {
                Button("All Controls & Effects…") { openDrawer(.controls) }
            }
        } label: {
            VStack(spacing: S.xs) {
                Image(systemName: "speedometer").font(F.reading).foregroundStyle(P.textPrimary)
                Text(t.modeLabel.live ?? "Mode").font(F.pill).lineLimit(1)
                Text("Switch").font(F.pill).foregroundStyle(P.powerDrawAccent).lineLimit(1)
            }
            .frame(maxWidth: .infinity).gloveTapTarget().padding(.vertical, S.sm)
            .background(P.surface2, in: RoundedRectangle(cornerRadius: M.controlRadius))
        }
    }

    private func control(_ title: String, _ icon: String, _ detail: String,
                         action: @escaping () -> Void) -> some View {
        Button {
            guard data.stopped else { return }
            taps += 1
            action()
        } label: {
            VStack(spacing: S.xs) {
                Image(systemName: icon).font(F.reading).foregroundStyle(P.textPrimary)
                Text(title).font(F.pill).lineLimit(1)
                Text(detail).font(F.pill).foregroundStyle(P.textSecondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity).gloveTapTarget().padding(.vertical, S.sm)
            .background(P.surface2, in: RoundedRectangle(cornerRadius: M.controlRadius))
        }
    }

    private var drawers: some View {
        VStack(spacing: S.xs) {
            ForEach(ParkedAction.Drawer.homeCases, id: \.self) { row in
                Button {
                    if row == .planner, let openPlanner { openPlanner() }
                    else if row != .planner, let openDrawer { openDrawer(row) }
                    else { send?(.open(row)) }
                } label: {
                    HStack {
                        Label(row.rawValue, systemImage: row.icon)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(P.textSecondary)
                    }.gloveTapTarget()
                }.disabled(send == nil && (row == .planner ? openPlanner == nil : openDrawer == nil))
            }
        }.cockpitCard().disabled(data.moving)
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
