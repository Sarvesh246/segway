import SwiftUI
import UIKit
import SwiftData

extension ParkedAction.Drawer: Identifiable {
    var id: String { rawValue }
}

struct RootView: View {
    @Environment(\.modelContext) private var context
    @State private var provider: CopilotProvider?
    @Bindable var appState: AppState
    @AppStorage("charge.awake") private var awake = false
    @AppStorage("cockpit.awake") private var keepScreen = true
    @AppStorage("home.motion") private var motion = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var previousIdleSetting: Bool?
    @Environment(\.scenePhase) private var phase

    private var ride: CockpitRide { appState.ride }

    init(appState: AppState = AppState()) {
        self.appState = appState
    }

    private var keepAwake: Bool {
        phase == .active && ((keepScreen && (appState.isCockpitManuallyPresented || ride.data.moving)) || (awake && ride.data.activeCharge != nil))
    }

    private func updateTimer(_ active: Bool) {
        if active {
            previousIdleSetting = previousIdleSetting ?? UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        } else if let previousIdleSetting {
            UIApplication.shared.isIdleTimerDisabled = previousIdleSetting
            self.previousIdleSetting = nil
        }
    }

    var body: some View {
        Group {
            // At crawl speed replace the entire menu hierarchy with the locked controls.
            // Above 2 mph latch the cockpit so a stoplight doesn't dismiss navigation.
            if appState.routeMode == .cockpit {
                CockpitHUDView(ride: ride) { appState.dismissCockpit() }
                    .transition(.move(edge: .leading).combined(with: .opacity))
            } else {
                ParkedDashboardView(
                    data: ride.data,
                    send: ride.send,
                    openPlanner: { appState.handle(.open(.planner)) },
                    openDrawer: { appState.handle(.open($0)) },
                    openCopilot: { appState.isCopilotPresented = !ride.data.moving },
                    proximity: ride.proximity,
                    onAttachRackPhoto: { photoData in
                        guard !ride.data.moving, let rackID = ride.data.parking?.id else { return }
                        let repo = ParkingRepository(container: context.container)
                        try? ride.proximity.attachRackPhoto(photoData, to: rackID, repository: repo, ride: ride)
                    },
                    openCockpit: { appState.presentCockpit() },
                    connecting: appState.bleManager.isConnecting,
                    connectionMessage: appState.lastBLEError,
                    controlMessage: appState.controlMessage,
                    controlMessageIsError: appState.controlMessageIsError,
                    busy: appState.controlBusy,
                    navigating: ride.guidanceID != nil
                )
                .modifier(ScooterPicker(appState: appState, inLab: false))
                .sheet(isPresented: $appState.isCopilotPresented) {
                    CopilotSheetView(ride: ride)
                }
                .sheet(isPresented: $appState.isCredentialImportPresented) {
                    CredentialImportSheet { _ in
                        appState.isCredentialImportPresented = false
                        Task { await appState.connectBLE() }
                    }
                }
                .sheet(item: $appState.activeDrawer) { item in
                    switch item {
                    case .controls:
                        ControlsPresetsSheet(
                            ride: ride,
                            applyDriveEffect: { await appState.applyDriveAmbientEffect($0) },
                            applyAmbientEffect: { effect, mode in await appState.setAmbientEffect(effect, for: mode) },
                            applyAmbientEnabled: { await appState.setAmbientEnabled($0) },
                            applyRideMode: { await appState.setRideMode($0) },
                            applyTailLightMode: { await appState.setTailLightMode($0) },
                            applyScooterSetting: { index, value in await appState.writeScooterSetting(index: index, value: value) },
                            loadScooterSettings: { await appState.readControllerSettings() },
                            cooldownRemaining: { await appState.ambientCooldownRemaining() }
                        )
                    case .battery: BatteryHealthView(ride: ride)
                    case .history: IntelligenceDashboardView(ride: ride)
                    case .planner: MultiStopPlannerSheet(ride: ride)
                    case .settings: SettingsSheet(appState: appState)
                    case .developer: RegisterLabView(appState: appState)
                    }
                }
                .fullScreenCover(isPresented: $appState.isPlannerPresented) {
                    ScooterMapView(ride: ride)
                }
            }
        }
        .animation(motion && !reduceMotion && !ride.data.moving ? DesignSystem.Motion.navigation : nil,
                   value: appState.routeMode)
        .alert("Ride history", isPresented: Binding(
            get: { ride.historyError != nil && !ride.data.moving },
            set: { if !$0 { ride.historyError = nil } }
        )) {
            Button("OK") { ride.historyError = nil }
        } message: { Text(ride.historyError ?? "") }
        .modifier(ChargingMonitor(ride: ride))
        .onAppear {
            ride.refreshEnergyProfile(in: context)
            if provider == nil {
                provider = CopilotProvider(ride: ride, context: context)
                provider?.connect()
            }
        }
        .task {
            await appState.autoConnectIfReady()
        }
        .onChange(of: ride.guidanceID) { _, id in
            if id != nil {
                appState.activeDrawer = nil
                appState.isCopilotPresented = false
                appState.isPlannerPresented = false
                appState.presentCockpit()
            }
        }
        .onChange(of: keepAwake, initial: true) { _, active in updateTimer(active) }
        .onDisappear { updateTimer(false) }
        .onChange(of: ride.data.moving) { _, moving in
            if moving {
                appState.isPlannerPresented = false
                appState.isCredentialImportPresented = false
                appState.bleManager.showingChoices = false
                appState.activeDrawer = nil
                appState.isCopilotPresented = false
            }
        }
        .onChange(of: ride.autoActivate, initial: true) { _, fast in
            if fast { appState.presentCockpit() }
        }
    }
}
