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
    @State private var taps = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var size
    private var t: ScooterTelemetry { data.telemetry }
    private var soc: ProvenancedValue<Double> { t.stateOfChargePercent.displayed(connected: data.connected) }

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
                Text("E3 Pro").font(F.reading)
                Spacer()
                if soc.value != nil { ProvenancePill(source: soc.provenance) }
                else { Text(data.connected ? "Connected" : "Offline").font(F.pill).foregroundStyle(P.textSecondary) }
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
                    let reading = t.isLocked.displayed(connected: data.connected)
                    Label(locked ? "Locked" : "Unlocked", systemImage: locked ? "lock.fill" : "lock.open")
                        .font(F.pill)
                        .foregroundStyle(reading.provenance.isStale ? P.staleText : P.textPrimary)
                        .provenancePill(for: reading)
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
        let count = size.isAccessibilitySize ? 2 : 4
        let locked = data.connected ? t.isLocked.live : nil
        let light = data.connected ? t.isHeadlightOn.live : nil
        let mode = data.connected ? t.rideMode.live : nil
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: S.xs), count: count)) {
            control(locked == true ? "Unlock" : "Lock", locked == true ? "lock.open" : "lock",
                    locked.map { .lock(!$0) }, t.isLocked.displayed(connected: data.connected).provenance)
            control("Headlight", "headlight.high.beam", light.map { .headlight(!$0) },
                    t.isHeadlightOn.displayed(connected: data.connected).provenance, active: light == true)
            control(mode?.rawValue.capitalized ?? "Mode", "speedometer", mode.map {
                .mode($0 == .eco ? .drive : $0 == .drive ? .sport : .eco)
            }, t.rideMode.displayed(connected: data.connected).provenance)
            control("RGB", "lightbulb", .chooseRGB, t.underglow.displayed(connected: data.connected).provenance)
        }
        .disabled(!data.stopped || send == nil)
    }

    private func control(_ title: String, _ icon: String, _ intent: ParkedAction?,
                         _ source: DataProvenance, active: Bool = false) -> some View {
        Button {
            guard let intent, data.stopped, let send else { return }
            taps += 1
            send(intent)
        } label: {
            VStack(spacing: S.xs) {
                Image(systemName: icon).font(F.reading).foregroundStyle(active ? P.powerDrawAccent : P.textPrimary)
                Text(title).font(F.pill)
                Text(source.hudLabel).font(F.pill).foregroundStyle(source.tint)
            }
            .frame(maxWidth: .infinity).gloveTapTarget().padding(.vertical, S.sm)
            .background(P.surface2, in: RoundedRectangle(cornerRadius: M.controlRadius))
        }.disabled(intent == nil || !data.stopped || send == nil)
    }

    private var drawers: some View {
        VStack(spacing: S.xs) {
            ForEach(ParkedAction.Drawer.allCases, id: \.self) { row in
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
