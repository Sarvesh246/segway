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
    private let credentials: KeychainCredentialStore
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
    private(set) var lastRGBWriteAt: Date?
    private(set) var lastWrittenRGB: RGBUnderglow?

    var routeMode: RouteMode {
        (isCockpitManuallyPresented || ride.autoActivate || ride.data.moving) ? .cockpit : .parked
    }

    var isWriteLocked: Bool {
        !ride.data.stopped || !isBLEConnected
    }

    init(
        ride: CockpitRide = CockpitRide(),
        credentials: KeychainCredentialStore = .shared,
        bleActor: ScooterBLEActor? = nil
    ) {
        self.ride = ride
        self.credentials = credentials
        self.bleActor = bleActor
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
            Task { await connectBLE() }
        case .release:
            Task { await releaseToSegwayApp() }
        case .lock, .headlight, .mode, .chooseRGB:
            guard !isWriteLocked else { return }
            lastBLEError = "Verified BLE write paths are pending Phase 0 hardware confirmation."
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
        lastBLEError = nil
        if let tx { txCounter = .measured(tx, at: date) }
        if let rx { rxCounter = .measured(rx, at: date) }
        if let rttMs { lastRTTMilliseconds = .measured(rttMs, at: date) }
        ride.data.connected = true
        ride.data.telemetry = telemetry
        if let speed = telemetry.speedMPH.live, let bleActor {
            Task { await bleActor.setRiding(speed > 0) }
        }
    }

    func handleBLEDisconnected(at date: Date = .now, reason: String? = nil) {
        let wasConnected = isBLEConnected
        isBLEConnected = false
        lastBLEError = reason
        txCounter = txCounter.displayed(connected: false)
        rxCounter = rxCounter.displayed(connected: false)
        lastRTTMilliseconds = lastRTTMilliseconds.displayed(connected: false)
        ride.data.connected = false
        ride.data.telemetry = Self.markStale(ride.data.telemetry, fallbackDate: date)
        ride.proximity.recordDisconnectAutoPark(
            wasConnected: wasConnected,
            lastCoordinate: ride.camera.value?.target,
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
        releasePauseUntil = now.addingTimeInterval(300)
        await bleActor?.releaseToSegwayApp()
        handleBLEDisconnected(at: now, reason: "Released to Segway App (5 min pause)")
    }

    func canWriteRGB(_ rgb: RGBUnderglow, now: Date = .now) -> Bool {
        if let lastWrittenRGB, lastWrittenRGB == rgb { return false }
        if let lastRGBWriteAt, now.timeIntervalSince(lastRGBWriteAt) < 30 { return false }
        return true
    }

    func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .active:
            if let until = releasePauseUntil, Date() >= until {
                releasePauseUntil = nil
            }
        case .background:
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

    func resolveGoogleMapsAPIKey() -> String? {
        if let stored = try? credentials.string(for: .googleMapsAPIKey),
           !stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return stored.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let bundled = Bundle.main.object(forInfoDictionaryKey: "GoogleMapsAPIKey") as? String,
           !bundled.isEmpty, !bundled.hasPrefix("$(") {
            return bundled
        }
        return nil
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
            isLocked: stale(t.isLocked),
            isHeadlightOn: stale(t.isHeadlightOn),
            underglow: stale(t.underglow),
            odometerMiles: stale(t.odometerMiles),
            chargeCycles: stale(t.chargeCycles),
            cellGroupVoltages: stale(t.cellGroupVoltages)
        )
    }
}
