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
    var controlBusy = false
    @ObservationIgnored var controlExpiry: Task<Void, Never>?
    var controlMessage: String?
    var controlMessageIsError = false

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
        if let pairing = try? KeychainCredentialStore.shared.loadBLEPairing() {
            restoreCachedStateIfNeeded(for: pairing.serial)
        }
    }

    func restoreCachedStateIfNeeded(for serial: Data) {
        guard ride.data.telemetry.stateOfChargePercent.value == nil,
              let cached = VehicleStateCache.restoreStaleTelemetry(for: serial) else { return }
        ride.data.telemetry = cached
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
        releasePauseUntil = nil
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
        var next = ride.data
        next.connected = true
        // A missed poll while riding isn't evidence of a stop.
        next.awaitingStop = telemetry.speedMPH.live.map { $0 != 0 } ?? next.moving
        next.telemetry = telemetry
        ride.data = next
        if next.moving {
            if next.parking != nil {
                ride.data.parking = nil
                ride.data.photo = nil
            }
            activeDrawer = nil
            isPlannerPresented = false
            isCredentialImportPresented = false
            isCopilotPresented = false
            bleManager.showingChoices = false
        }
        if ride.autoActivate { presentCockpit() }
    }

    func handleBLEDisconnected(at date: Date = .now, reason: String? = nil) {
        let wasConnected = isBLEConnected
        let parked = ride.data.stopped || ride.data.telemetry.isScooterAwake.live == false
        let location = parked && ride.showPosition ? ride.camera.live?.target : nil
        isBLEConnected = false
        lastBLEError = reason
        if controlMessage?.contains("Power off sent") != true {
            controlMessage = nil
            controlMessageIsError = false
        }
        txCounter = txCounter.displayed(connected: false)
        rxCounter = rxCounter.displayed(connected: false)
        lastRTTMilliseconds = lastRTTMilliseconds.displayed(connected: false)
        ride.data.awaitingStop = false
        ride.data.connected = false
        ride.planning.maps.removeAll()
        ride.planning.result = nil
        ride.data.telemetry = Self.markStale(ride.data.telemetry, fallbackDate: date)
        ride.proximity.recordDisconnectAutoPark(
            wasConnected: wasConnected,
            lastCoordinate: location,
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
        guard !ride.data.moving else { return }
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
            // Preserve the current sheet when switching apps to copy a key or pairing link.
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
