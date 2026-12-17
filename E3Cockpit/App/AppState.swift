import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class AppState {
    enum RouteMode: Equatable, Sendable {
        case parked
        case cockpit
    }

    let ride: CockpitRide
    private(set) var bleActor: ScooterBLEActor?
    let bleManager = ScooterBLEConnectionManager()

    var isCockpitManuallyPresented = false
    var isPlannerPresented = false
    var isCopilotPresented = false
    var isCredentialImportPresented = false
    var activeDrawer: ParkedAction.Drawer?

    private(set) var isBLEConnected = false
    private(set) var releasePauseUntil: Date?
    private(set) var txCounter: ProvenancedValue<UInt16> = .unavailable(reason: "BLE offline")
    private(set) var rxCounter: ProvenancedValue<UInt16> = .unavailable(reason: "BLE offline")
    private(set) var lastRTTMilliseconds: ProvenancedValue<Double> = .unavailable(reason: "BLE offline")
    private(set) var lastBLEError: String?

    var routeMode: RouteMode {
        (isCockpitManuallyPresented || ride.autoActivate || ride.data.moving) ? .cockpit : .parked
    }

    var isWriteLocked: Bool {
        !ride.data.stopped || !isBLEConnected
    }

    init(
        ride: CockpitRide = CockpitRide(),
        bleActor: ScooterBLEActor? = nil
    ) {
        self.ride = ride
        self.bleActor = bleActor
        self.ride.automation.executor = AppStateCommandBridge(appState: self)
        self.ride.send = { [weak self] action in
            self?.handle(action)
        }
    }

    func attachBLEActor(_ actor: ScooterBLEActor) {
        self.bleActor = actor
    }

    func toggleCockpitManual() {
        isCockpitManuallyPresented.toggle()
    }

    func presentCockpit() {
        isCockpitManuallyPresented = true
    }

    func dismissCockpit() {
        guard !ride.data.moving else { return }
        isCockpitManuallyPresented = false
    }

    func handle(_ action: ParkedAction) {
        switch action {
        case .open(.planner):
            guard !ride.data.moving else { return }
            isPlannerPresented = true
        case .open(let drawer):
            guard !ride.data.moving else { return }
            activeDrawer = drawer
        case .copilot:
            guard !ride.data.moving else { return }
            isCopilotPresented = true
        case .connectBLE:
            guard !ride.data.moving, !isBLEConnected else { return }
            Task { await connectBLE() }
        case .release:
            Task { await releaseToSegwayApp() }
        case .chooseRGB:
            guard !isWriteLocked else { return }
            activeDrawer = .controls
        case .mode(let mode):
            guard !isWriteLocked else { return }
            let gear: E3Gear = switch mode { case .eco: .eco; case .drive: .drive; case .sport: .sport }
            Task { _ = await setRideMode(gear) }
        case .lock(let locked):
            guard isBLEConnected, !ride.data.moving else { return }
            Task { _ = await setScooterLocked(locked) }
        case .wake:
            guard isBLEConnected, !ride.data.moving else { return }
            Task { _ = await wakeScooter() }
        case .headlight:
            guard !isWriteLocked else { return }
            lastBLEError = "Use the handlebar button for the front headlight."
        case .chargeGuard(let enabled):
            guard !isWriteLocked else { return }
            ride.data.charging?.guardEnabled = enabled
        case .tonight:
            guard !ride.data.moving else { return }
            activeDrawer = .battery
        case .reviewErrand:
            guard !ride.data.moving else { return }
            if let plan = ride.data.errandPairing?.updatedPlan {
                ride.planning.result = PlannerResult(
                    plan: plan,
                    feasibility: FeasibilityResult(status: .feasible, minimumSoCPercent: .estimated(10, confidence: 0.8, sampleCount: 1)),
                    maximumDwell: [:],
                    returnGains: [:]
                )
            }
            isPlannerPresented = true
        case .walkBack:
            break
        }
    }

    func applyDatebookIntelligence(itinerary: DailyItineraryResult?, errand: CrossDayErrandPairing?) {
        ride.data.applyDatebookIntelligence(itinerary: itinerary, errand: errand)
    }

    func connectBLE(to deviceID: UUID? = nil) async {
        await bleManager.connect(to: deviceID, appState: self)
    }

    func setBLEError(_ message: String?) {
        lastBLEError = message
    }

    func markBLEConnected() {
        isBLEConnected = true
        lastBLEError = nil
        ride.data.connected = true
    }

    func updateBLECounters(tx: UInt16, rx: UInt16, at date: Date = .now) {
        txCounter = .measured(tx, at: date)
        rxCounter = .measured(rx, at: date)
    }

    func applyLiveTelemetry(_ telemetry: ScooterTelemetry, tx: UInt16? = nil, rx: UInt16? = nil, rttMs: Double? = nil) {
        let date = Date()
        isBLEConnected = true
        if let tx { txCounter = .measured(tx, at: date) }
        if let rx { rxCounter = .measured(rx, at: date) }
        if let rttMs { lastRTTMilliseconds = .measured(rttMs, at: date) }
        ride.data.connected = true
        ride.data.telemetry = telemetry
    }

    func handleBLEDisconnected(at date: Date = .now, reason: String? = nil) {
        let wasConnected = isBLEConnected
        isBLEConnected = false
        lastBLEError = reason
        txCounter = txCounter.displayed(connected: false)
        rxCounter = rxCounter.displayed(connected: false)
        lastRTTMilliseconds = lastRTTMilliseconds.displayed(connected: false)
        ride.data.connected = false
        ride.planning.maps.removeAll()
        ride.planning.result = nil
        ride.data.telemetry = Self.markStale(ride.data.telemetry, fallbackDate: date)
        ride.proximity.recordDisconnectAutoPark(
            wasConnected: wasConnected,
            lastCoordinate: ride.camera.live?.target,
            at: date,
            ride: ride
        )
        if var charging = ride.data.charging {
            charging.pluggedIn = charging.pluggedIn.displayed(connected: false)
            charging.watts = charging.watts.displayed(connected: false)
            charging.eighty = charging.eighty.displayed(connected: false)
            charging.full = charging.full.displayed(connected: false)
            ride.data.charging = charging
        }
    }

    func releaseToSegwayApp(now: Date = .now) async {
        bleManager.cancelAutoReconnect()
        releasePauseUntil = now.addingTimeInterval(300)
        await bleActor?.releaseToSegwayApp()
        handleBLEDisconnected(at: now, reason: "Paused for Segway app (5 min)")
    }

    func canWriteRGB(_ rgb: RGBUnderglow, now: Date = .now) -> Bool {
        ride.automation.canWriteRGB(rgb, now: now)
    }

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            if let until = releasePauseUntil, Date() >= until {
                releasePauseUntil = nil
            }
            Task { await autoConnectIfReady() }
        case .background:
            bleManager.cancelAutoReconnect()
            if !ride.data.moving {
                activeDrawer = nil
                isCopilotPresented = false
            }
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    private static func markStale(_ t: ScooterTelemetry, fallbackDate: Date) -> ScooterTelemetry {
        func stale<V: Sendable>(_ v: ProvenancedValue<V>) -> ProvenancedValue<V> {
            switch v.provenance {
            case .measured(let measuredAt):
                return v.value.map { .stale($0, lastMeasured: measuredAt) } ?? v
            case .estimated, .stale, .unavailable:
                return v
            }
        }
        return ScooterTelemetry(
            speedMPH: stale(t.speedMPH),
            batteryVoltage: stale(t.batteryVoltage),
            batteryCurrentAmps: stale(t.batteryCurrentAmps),
            powerWatts: stale(t.powerWatts),
            stateOfChargePercent: stale(t.stateOfChargePercent),
            controllerTemperatureCelsius: stale(t.controllerTemperatureCelsius),
            batteryTemperatureCelsius: stale(t.batteryTemperatureCelsius),
            rideMode: stale(t.rideMode),
            walkMode: t.walkMode.map { stale($0) },
            isLocked: stale(t.isLocked),
            isScooterAwake: stale(t.isScooterAwake),
            isHeadlightOn: stale(t.isHeadlightOn),
            underglow: stale(t.underglow),
            ambient: AmbientLighting(
                enabled: stale(t.ambient.enabled),
                eco: stale(t.ambient.eco),
                drive: stale(t.ambient.drive),
                sport: stale(t.ambient.sport)
            ),
            odometerMiles: stale(t.odometerMiles),
            chargeCycles: stale(t.chargeCycles),
            cellGroupVoltages: stale(t.cellGroupVoltages)
        )
    }
}
