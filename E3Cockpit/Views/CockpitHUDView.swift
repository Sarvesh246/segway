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

    @ViewBuilder
    private var hudAdvisoryPills: some View {
        VStack(spacing: S.xs) {
            if let wet = ride.weatherAdvice.wetCautionText {
                advisoryPill(wet, icon: "cloud.rain.fill", tint: P.caution)
            }
            if let stress = ride.powerStress, stress.level != .nominal {
                advisoryPill(stress.summary, icon: "bolt.trianglebadge.exclamationmark", tint: stress.level == .critical ? P.critical : P.caution)
            }
            if ride.roughSurfaceAhead {
                advisoryPill("Rough surface ahead", icon: "exclamationmark.triangle", tint: P.caution)
            }
            if let alert = ride.geofenceAlert {
                advisoryPill(alert.headline, icon: "mappin.and.ellipse", tint: alert.isInside ? P.critical : P.caution)
            }
            if ride.weatherAdvice.shouldNudgeHeadlight {
                Button {
                    ride.send?(.headlight(true))
                } label: {
                    advisoryPill("After sunset · Turn on headlight", icon: "headlight.low.beam.fill", tint: P.powerDrawAccent)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func advisoryPill(_ text: String, icon: String, tint: Color) -> some View {
        Label(text, systemImage: icon)
            .font(F.pill)
            .foregroundStyle(P.textPrimary)
            .padding(.horizontal, S.md)
            .padding(.vertical, S.xs)
            .background(P.surface1.opacity(0.92), in: DesignSystem.Metrics.capsule)
            .overlay(DesignSystem.Metrics.capsule.strokeBorder(tint.opacity(0.7), lineWidth: 1))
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
