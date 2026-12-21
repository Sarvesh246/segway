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
                    openPlanner: {
                        appState.mapsOpensSearch = false
                        appState.handle(.open(.planner))
                    },
                    openSearch: {
                        appState.mapsOpensSearch = true
                        appState.handle(.open(.planner))
                    },
                    openDrawer: { appState.handle(.open($0)) },
                    openCopilot: { appState.isCopilotPresented = !ride.data.moving },
                    proximity: ride.proximity,
                    onAttachRackPhoto: { photoData in
                        // Riders take this photo while standing next to the locked scooter.
                        guard !ride.data.moving, let rackID = appState.parkingIDForPhoto() else { return }
                        let repo = ParkingRepository(container: context.container)
                        do {
                            try ride.proximity.attachRackPhoto(photoData, to: rackID, repository: repo, ride: ride)
                            if let card = ride.data.parking { ParkedCardStore.save(card) }
                        } catch {
                            appState.emitCommandMessage("Couldn’t save rack photo.", isError: true, feedback: .error)
                        }
                    },
                    openCockpit: { appState.presentCockpit() },
                    connecting: appState.bleManager.isConnecting,
                    connectionMessage: appState.lastBLEError,
                    controlMessage: appState.controlMessage,
                    controlMessageIsError: appState.controlMessageIsError,
                    busy: appState.controlBusy,
                    navigating: ride.guidanceID != nil,
                    rainWindowNudge: ride.weatherAdvice.rainWindowNudge,
                    openRadar: { ride.showRadarSheet = true },
                    openMaintenance: { ride.showMaintenanceSheet = true },
                    openParkAndLock: { ride.showParkAndLockSheet = true }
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
                            applyDriveEffect: { effect in
                                await appState.exclusive(busy: .skippedDuplicate) { await appState.applyDriveAmbientEffect(effect) }
                            },
                            applyAmbientEffect: { effect, mode in
                                await appState.exclusive(busy: .skippedDuplicate) { await appState.setAmbientEffect(effect, for: mode) }
                            },
                            applyAmbientEnabled: { enabled in
                                await appState.exclusive(busy: .skippedDuplicate) { await appState.setAmbientEnabled(enabled) }
                            },
                            applyTailLightMode: { mode in
                                await appState.exclusive(busy: .skippedDuplicate) { await appState.setTailLightMode(mode) }
                            },
                            applyScooterSetting: { index, value in
                                await appState.exclusive(busy: .skippedDuplicate) {
                                    await appState.writeScooterSetting(index: index, value: value)
                                }
                            },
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
                .sheet(item: Binding(
                    get: { ride.data.moving ? nil : ride.pendingRideSummary },
                    set: { ride.pendingRideSummary = $0 }
                )) { summary in
                    RideSummarySheet(summary: summary)
                }
                .sheet(isPresented: Binding(
                    get: { !ride.data.moving && ride.showRadarSheet },
                    set: { ride.showRadarSheet = $0 }
                )) {
                    ScooterRadarSheet(appState: appState)
                }
                .sheet(isPresented: Binding(
                    get: { !ride.data.moving && ride.showParkAndLockSheet },
                    set: { ride.showParkAndLockSheet = $0 }
                )) {
                    ParkAndLockSheet(appState: appState)
                }
                .sheet(isPresented: Binding(
                    get: { !ride.data.moving && ride.showMaintenanceSheet },
                    set: { ride.showMaintenanceSheet = $0 }
                )) {
                    MaintenanceSheet(
                        odometerMiles: ride.data.telemetry.odometerMiles.value,
                        moving: ride.data.moving
                    )
                }
            }
        }
        // Maps slides in from the side it was swiped from.
        .overlay {
            if appState.isPlannerPresented && appState.routeMode == .parked {
                ScooterMapView(ride: ride, startSearching: appState.mapsOpensSearch) {
                    appState.isPlannerPresented = false
                }
                .transition(.move(edge: .trailing))
            }
        }
        .animation(motion && !reduceMotion ? DesignSystem.Motion.navigation : nil, value: appState.isPlannerPresented)
        .overlay(alignment: .top) {
            if let message = appState.controlMessage, appState.activeDrawer == nil {
                FloatingCommandToast(
                    message: message,
                    isError: appState.controlMessageIsError,
                    dismiss: { appState.dismissControlMessage() }
                )
                // Sit below the cockpit's turn banner rather than on top of it.
                .padding(.top, appState.routeMode == .cockpit
                         ? DesignSystem.Metrics.minimumTouchTarget + DesignSystem.Spacing.xxl : DesignSystem.Spacing.sm)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(motion && !reduceMotion && !ride.data.moving ? DesignSystem.Motion.navigation : nil,
                   value: appState.routeMode)
        .animation(reduceMotion ? nil : DesignSystem.Motion.snappy, value: appState.controlMessage)
        .sensoryFeedback(trigger: appState.commandFeedbackID) { _, _ in
            switch appState.commandFeedback {
            case .success: return DesignSystem.Haptics.success
            case .error: return DesignSystem.Haptics.warning
            case .none: return nil
            }
        }
        .alert("Ride history", isPresented: Binding(
            get: { ride.historyError != nil && !ride.data.moving },
            set: { if !$0 { ride.historyError = nil } }
        )) {
            Button("OK") { ride.historyError = nil }
        } message: { Text(ride.historyError ?? "") }
        .modifier(ChargingMonitor(ride: ride))
        .modifier(LinkApprovalDialog(appState: appState))
        .onAppear {
            ride.refreshEnergyProfile(in: context)
            if provider == nil {
                provider = CopilotProvider(ride: ride, context: context, conditions: .shared)
                // Coarse fixes are enough to answer "what's nearby", including indoors.
                let location = TripLocation()
                location.requiredAccuracy = 200
                location.lookupTimeout = .seconds(5)
                let handlers = CopilotToolHandlers(ride: ride, modelContext: context,
                                                   location: location, calendar: TripSources())
                provider?.mobility = MobilityCopilotService(handlers: handlers, modelContext: context)
                provider?.connect()
            }
        }
        .overlay(alignment: .bottom) {
            ImpactCheckInBanner(phase: ride.motionMonitor.impactPhase) {
                ride.motionMonitor.cancelCheckIn()
            }
            .padding(.bottom, DesignSystem.Spacing.xl)
        }
        .task {
            await appState.autoConnectIfReady()
            await appState.refreshCommuteWeatherAdvice()
        }
        .onChange(of: ride.guidanceID) { _, id in
            if id != nil {
                Task {
                    // Let the sheet that started the ride finish closing before swapping screens.
                    try? await Task.sleep(for: .milliseconds(450))
                    appState.activeDrawer = nil
                    appState.isCopilotPresented = false
                    appState.isPlannerPresented = false
                    appState.presentCockpit()
                }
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
    }
}
