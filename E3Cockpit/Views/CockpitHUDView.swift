import SwiftData
import SwiftUI

struct CockpitHUDView: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    let ride: CockpitRide
    var exit: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var phase
    @AppStorage("controls.metric") private var metric = false
    @State private var recenter = 0
    @State private var tracker: LiveTripTracker?
    @State private var locationDenied = false
    @State private var bottomInset: CGFloat = 120

    var body: some View {
        ZStack {
            RideMap(
                camera: ride.trackingCamera,
                cameraController: ride.cameraController,
                tracking: ride.showPosition,
                layers: ride.stop?.layers ?? .init(),
                interactive: !ride.data.moving,
                riding: true,
                recenter: recenter,
                bottomInset: bottomInset,
                riderPosition: ride.riderPosition,
                useGoogle: ride.nativeRoute ? false : nil
            )
            .ignoresSafeArea()
            .allowsHitTesting(!ride.data.moving)

            if !ride.showPosition {
                CockpitAcquiringView(denied: locationDenied)
                    .transition(.opacity)
            }

            VStack(spacing: S.sm) {
                CockpitTopBanner(ride: ride, locationDenied: locationDenied, metric: metric, exit: exit)
                hudAdvisoryPills
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: S.sm) {
                    CockpitTelemetryCluster(ride: ride, metric: metric)
                        // Without this the panel and the spacer split the width and the speed shrinks.
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                    CockpitActionCluster(
                        ride: ride,
                        onRecenter: {
                            ride.cameraController.recenter()
                            recenter += 1
                        },
                        onEndRoute: {
                            ride.finishRecording(in: context.container, completed: ride.arrivedAtFinalStop)
                            ride.navigate?(.end)
                            exit()
                        },
                        onNextStop: {
                            ride.navigate?(.next)
                        }
                    )
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomInset = $0 + S.lg }
            }
            .padding(.horizontal, S.md)
            .padding(.vertical, S.sm)
        }
        .animation(DesignSystem.Motion.navigation, value: ride.showPosition)
        .foregroundStyle(P.textPrimary)
        .font(F.detail)
        .monospacedDigit()
        .background(P.canvas.ignoresSafeArea())
        .buttonStyle(.cockpitPress)
        .onChange(of: ride.data.moving, initial: true) { _, moving in
            if moving { ride.cameraController.recenter(); recenter += 1 }
        }
        .onAppear { syncTracker(); locationDenied = tracker?.locationDenied == true }
        .onChange(of: phase) { _, active in
            if active == .active { locationDenied = tracker?.locationDenied == true }
        }
        .onChange(of: ride.camera.provenance) { locationDenied = tracker?.locationDenied == true }
        .onChange(of: ride.stop != nil) { _, active in if active { syncTracker() } }
        .onDisappear {
            if ride.stop == nil { ride.finishRecording(in: context.container) }
        }
        .brightness(ride.weatherAdvice.shouldDimNightHUD ? -0.14 : 0)
    }

    private struct AdvisoryItem: Identifiable {
        let id: String
        let text: String
        let icon: String
        let tint: Color
        var isHeadlightNudge: Bool = false
    }

    private var prioritizedAdvisories: [AdvisoryItem] {
        var items: [AdvisoryItem] = []
        if let alert = ride.geofenceAlert {
            items.append(.init(id: "geo", text: alert.headline, icon: "mappin.and.ellipse",
                               tint: alert.isInside ? P.critical : P.caution))
        }
        if let stress = ride.powerStress, stress.level != .nominal {
            items.append(.init(id: "stress", text: stress.summary, icon: "bolt.trianglebadge.exclamationmark",
                               tint: stress.level == .critical ? P.critical : P.caution))
        }
        if ride.roughSurfaceAhead {
            items.append(.init(id: "rough", text: "Rough surface ahead", icon: "exclamationmark.triangle", tint: P.caution))
        }
        if let wet = ride.weatherAdvice.wetCautionText {
            items.append(.init(id: "wet", text: wet, icon: "cloud.rain.fill", tint: P.caution))
        }
        if ride.weatherAdvice.shouldNudgeHeadlight && !ride.data.moving {
            items.append(.init(id: "headlight", text: "After sunset · Turn on headlight",
                               icon: "headlight.low.beam.fill", tint: P.powerDrawAccent, isHeadlightNudge: true))
        }
        return Array(items.prefix(2))
    }

    @ViewBuilder
    private var hudAdvisoryPills: some View {
        VStack(spacing: S.xs) {
            ForEach(prioritizedAdvisories) { item in
                if item.isHeadlightNudge {
                    Button {
                        ride.send?(.headlight(true))
                    } label: {
                        advisoryPill(item.text, icon: item.icon, tint: item.tint, interactive: true)
                    }
                    .buttonStyle(.cockpitPress)
                } else {
                    advisoryPill(item.text, icon: item.icon, tint: item.tint, interactive: false)
                }
            }
        }
    }

    private func advisoryPill(_ text: String, icon: String, tint: Color, interactive: Bool) -> some View {
        HStack(spacing: S.xs + 2) {
            Image(systemName: icon)
                .font(F.pill.bold())
                .foregroundStyle(tint)
            Text(text)
                .font(F.pill.bold())
                .foregroundStyle(P.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, S.md)
        .frame(minHeight: interactive ? 44 : 30)
        .background(P.surface1.opacity(0.94), in: DesignSystem.Metrics.capsule)
        .overlay(DesignSystem.Metrics.capsule.strokeBorder(tint.opacity(0.65), lineWidth: 1))
    }

    private func syncTracker() {
        let active = ride.liveTracker ?? tracker ?? LiveTripTracker(ride: ride)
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
}
