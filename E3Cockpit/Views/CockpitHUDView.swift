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
