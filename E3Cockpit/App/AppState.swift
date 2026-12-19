import Foundation
import Observation
import SwiftData
import SwiftUI

@MainActor
@Observable
final class AppState {
    enum RouteMode: Equatable, Sendable {
        case parked
        case cockpit
    }

    static let releasePauseKey = "ble.releasePauseUntil"

    let ride: CockpitRide
    private(set) var bleActor: ScooterBLEActor?
    let bleManager: ScooterBLEConnectionManager
    @ObservationIgnored let defaults: UserDefaults

    var isCockpitManuallyPresented = false
    var isPlannerPresented = false
    /// True when Maps was opened from "Where to?" and should show search immediately.
    var mapsOpensSearch = false
    var isCopilotPresented = false
    var isCredentialImportPresented = false
    var activeDrawer: ParkedAction.Drawer?
    /// A scooter-changing link waiting for the rider to approve it.
    var pendingLinkRoute: SegwayPlusRoute?

    var isBLEConnected = false
    var releasePauseUntil: Date? {
        didSet { defaults.set(releasePauseUntil, forKey: Self.releasePauseKey) }
    }
    var txCounter: ProvenancedValue<UInt16> = .unavailable(reason: "BLE offline")
    var rxCounter: ProvenancedValue<UInt16> = .unavailable(reason: "BLE offline")
    var lastRTTMilliseconds: ProvenancedValue<Double> = .unavailable(reason: "BLE offline")
    private(set) var lastBLEError: String?
    enum CommandFeedback: Equatable, Sendable {
        case none, success, error
    }

    var controlBusy = false
    @ObservationIgnored private var controlGeneration = 0
    @ObservationIgnored var controlExpiry: Task<Void, Never>?
    var controlMessage: String?
    var controlMessageIsError = false
    private(set) var commandFeedbackID = 0
    private(set) var commandFeedback: CommandFeedback = .none

    @ObservationIgnored var telemetrySerial: Data?
    /// Set by the app once local storage opens, so parking can match and keep rack photos.
    @ObservationIgnored var modelContainer: ModelContainer? {
        didSet { restoreParkedPhoto() }
    }

    func dismissControlMessage() {
        controlExpiry?.cancel()
        controlMessage = nil
        controlMessageIsError = false
    }

    func emitCommandMessage(_ message: String, isError: Bool, feedback: CommandFeedback = .none) {
        controlMessage = message
        controlMessageIsError = isError
        if feedback != .none {
            commandFeedback = feedback
            commandFeedbackID &+= 1
        }
        controlExpiry?.cancel()
        controlExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(2_200)) } catch { return }
            self?.controlMessage = nil
            self?.controlMessageIsError = false
        }
    }

    /// One scooter command at a time. The token stops an old task releasing a newer command's lock.
    func beginControl() -> Int? {
        guard !controlBusy else { return nil }
        controlBusy = true
        controlGeneration &+= 1
        return controlGeneration
    }

    func endControl(_ token: Int) {
        if token == controlGeneration { controlBusy = false }
    }

    func exclusive<T: Sendable>(busy: T, _ operation: @MainActor () async -> T) async -> T {
        guard let token = beginControl() else { return busy }
        defer { endControl(token) }
        return await operation()
    }

    var routeMode: RouteMode {
        (isCockpitManuallyPresented || ride.autoActivate || ride.data.moving) ? .cockpit : .parked
    }

    var isWriteLocked: Bool {
        !ride.data.stopped || !isBLEConnected
    }

    var isReleasePaused: Bool {
        (releasePauseUntil ?? .distantPast) > Date()
    }

    var isBackgroundRideActive: Bool {
        ride.liveTracker?.allowsBackgroundLocationUpdates == true
            || ride.liveTracker?.isTracking == true
            || ride.data.moving
    }

    init(
        ride: CockpitRide = CockpitRide(),
        bleActor: ScooterBLEActor? = nil,
        bleManager: ScooterBLEConnectionManager = ScooterBLEConnectionManager(),
        defaults: UserDefaults = .standard
    ) {
        self.ride = ride
        self.bleActor = bleActor
        self.bleManager = bleManager
        self.defaults = defaults
        let pause = defaults.object(forKey: Self.releasePauseKey) as? Date
        self.releasePauseUntil = pause.flatMap { $0 > Date() ? $0 : nil }
        // Bluetooth restoration can call back before SwiftUI reports a scene phase.
        self.bleManager.lastAppState = self
        self.ride.automation.executor = AppStateCommandBridge(appState: self)
        self.ride.agent = self
        self.ride.send = { [weak self] action in
            self?.handle(action)
        }
        self.ride.copilotWake = { [weak self] in
            guard let self else { return "Reopen Segway + and try again." }
            return await self.wakeForCopilot()
        }
        if let saved = defaults.data(forKey: CockpitRide.batteryLogKey) { ride.batteryLog.restore(from: saved) }
        if let pairing = try? KeychainCredentialStore.shared.loadBLEPairing() {
            restoreCachedStateIfNeeded(for: pairing.serial)
        }
    }

    func restoreCachedStateIfNeeded(for serial: Data) {
        // Never show one scooter's readings after pairing another.
        if let previous = telemetrySerial, previous != serial {
            ride.data.telemetry = .unavailable(reason: "Waiting for scooter")
        }
        telemetrySerial = serial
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

    func releaseToSegwayApp(now: Date = .now) async {
        guard !ride.data.moving else { return }
        // Stop the monitor first so the deliberate disconnect isn't reported as a drop.
        bleManager.stopSessionMonitor()
        releasePauseUntil = now.addingTimeInterval(300)
        await bleActor?.releaseToSegwayApp()
        handleBLEDisconnected(at: now, reason: "Paused for Segway app (5 min)")
    }

    func resumeFromSegwayPause() async {
        releasePauseUntil = nil
        await bleActor?.endReleasePause()
        setBLEError(nil)
        await connectBLE()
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
            bleManager.handleScenePhase(.active, appState: self, keepAliveForRide: isBackgroundRideActive)
            if !isBLEConnected {
                Task { await autoConnectIfReady() }
            }
        case .background:
            bleManager.handleScenePhase(.background, appState: self, keepAliveForRide: isBackgroundRideActive)
            // Preserve the current sheet when switching apps to copy a key or pairing link.
        case .inactive:
            bleManager.handleScenePhase(.inactive, appState: self, keepAliveForRide: isBackgroundRideActive)
        @unknown default:
            break
        }
    }
}
