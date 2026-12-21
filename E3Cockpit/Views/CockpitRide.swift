import Foundation
import SwiftData
import Observation

/// Navigation publishes the current maneuver and segment geometry together.
struct CockpitStop {
    typealias Map = GoogleMapBridgeView

    struct Maneuver: Sendable {
        var instruction: String
        var symbol: String
    }

    struct Leg {
        var turn: ProvenancedValue<Maneuver>
        var segments: [Map.Segment]
        var distanceMiles: ProvenancedValue<Double>
        var kind: Map.RouteKind
    }

    var rack: Map.Rack
    var destination: String
    /// The planner routes the riding leg to rack.coordinate, then walks to destination.
    var ride: Leg
    var walk: Leg?
    var reachedRack: ProvenancedValue<Bool>
    var eta: ProvenancedValue<Date>
    var arrivalPercent: ProvenancedValue<Double>
    var finalPercent: ProvenancedValue<Double>
    var roundTrip: Bool
    /// Signed whole minutes supplied by scheduling. Positive means early.
    var bufferMinutes: ProvenancedValue<Int>

    var walking: Bool {
        walk != nil && reachedRack.value == true && !reachedRack.provenance.isStale
    }

    var leg: Leg {
        if walking, let walk { return walk }
        return ride
    }

    var layers: Map.Layers {
        Map.Layers(segments: leg.segments, routeKind: leg.kind, racks: [rack])
    }
}

@MainActor @Observable
final class CockpitRide {
    enum Thermal: String, Sendable { case normal, warm, hot }
    enum RouteAction { case end, next }

    static let batteryLogKey = "battery.log"
    var batteryLog = BatteryLog()
    @ObservationIgnored private var batteryLogSavedAt = Date.distantPast
    var webhookStatus: String?
    var energyBaselines = EnergyBaselines()
    var learnedCapacityWh: P3<Double> = .unavailable(reason: "No learned capacity")
    var data = ParkedSnapshot() {
        didSet {
            batteryLog.record(data.telemetry, connected: data.connected,
                              pluggedIn: data.charging?.pluggedIn.live, watts: watts)
            refreshLiveRange()
            persistBatteryLog()
        }
    }
    let planning = TripPlanning()
    let copilot = CopilotSession()
    let proximity = ProximityManager()
    let chargingGuard = ChargingGuardService()
    let automation = VehicleAutomationService()
    let radar = ScooterRadarService()
    let antiTheft = AntiTheftWatchService()
    let motionMonitor = RideMotionMonitor()
    let geofences = CampusGeofenceStore.shared
    var weatherWindow: WeatherWindow? = nil
    var weatherAdvice = CommuteWeatherAdvice()
    var powerStress: PowerStressAssessment? = nil
    var geofenceAlert: GeofenceApproachAlert? = nil
    var roughSurfaceAhead = false
    var showParkAndLockSheet = false
    var showRadarSheet = false
    var showMaintenanceSheet = false
    struct RouteEnergyProfile: Sendable {
        let plannedRouteWh: Double?
        let segmentProfile: [(endMeters: Double, wh: Double)]
        let returnLegWh: Double?
        let usableCapacityWh: Double
        let capacityProvenance: DataProvenance
    }

    var historyError: String?
    var pendingRideSummary: RideSummary?
    var predictedTrip = TripMetrics.unavailable(reason: "Free ride")
    var routeEnergyProfile: RouteEnergyProfile?
    var onValidatedFix: ((GeoCoordinate, Date, Double) -> Void)?
    var liveTracker: LiveTripTracker?
    var speechCoordinator = NavigationAnnouncementCoordinator()
    let cameraController = NavigationCameraController()
    var camera: ProvenancedValue<GoogleMapBridgeView.Camera> = .unavailable(reason: "No location")
    var stop: CockpitStop?
    var nativeRoute = false
    var guidanceID: UUID?
    var hasNext = false
    /// True once the final rack of a guided route has been reached.
    var arrivedAtFinalStop = false
    var offRoute = false
    /// Set only while a route planner can rebuild the active leg.
    var requestReroute: (() -> Void)?
    /// Combined motor/controller severity from the telemetry engine.
    var thermal: ProvenancedValue<Thermal> = .unavailable(reason: "No thermal assessment")
    /// Set by the telemetry adapter once the source's current convention is known.
    var positiveMeansDraw: Bool? = UserDefaults.standard.object(forKey: "telemetry.positiveMeansDraw") as? Bool
    @ObservationIgnored private var powerSignVotes = (positive: 0, total: 0)
    var send: ((ParkedAction) -> Void)?
    /// Connects and powers on after the rider approves it in Copilot. Returns a failure message.
    var copilotWake: (@MainActor () async -> String?)?
    @ObservationIgnored weak var agent: (any CopilotAgentHost)?
    var mapRequest: MapRequest?
    /// Bumped when Copilot moves the rider elsewhere, so open sheets close.
    var sheetDismissals = 0
    var navigate: ((RouteAction) -> Void)?

    /// Riding is mostly motor draw, so learn the sign from a clear majority. One downhill regen
    /// sample must never decide it.
    func learnPowerDirection(_ rawWatts: Double) {
        guard positiveMeansDraw == nil, abs(rawWatts) > 15 else { return }
        powerSignVotes.total += 1
        if rawWatts > 0 { powerSignVotes.positive += 1 }
        guard powerSignVotes.total >= 20 else { return }
        let share = Double(powerSignVotes.positive) / Double(powerSignVotes.total)
        guard share >= 0.85 || share <= 0.15 else { return }
        positiveMeansDraw = share >= 0.85
        UserDefaults.standard.set(positiveMeansDraw, forKey: "telemetry.positiveMeansDraw")
    }

    var autoActivate: Bool {
        data.connected && (data.telemetry.speedMPH.live ?? 0) > 2
    }

    var watts: ProvenancedValue<Double> {
        guard let positiveMeansDraw else { return .unavailable(reason: "Unknown power direction") }
        return data.telemetry.powerWatts.displayed(connected: data.connected)
            .map { positiveMeansDraw ? $0 : -$0 }
    }

    /// Sag samples and charge peaks outlive an app relaunch.
    private func persistBatteryLog() {
        guard !batteryLog.samples.isEmpty || !batteryLog.peaks.isEmpty,
              Date().timeIntervalSince(batteryLogSavedAt) > 15, let encoded = batteryLog.encoded() else { return }
        batteryLogSavedAt = .now
        UserDefaults.standard.set(encoded, forKey: Self.batteryLogKey)
    }

    var headlight: Bool? { data.connected ? data.telemetry.isHeadlightOn.live : nil }

    func locationLost() {
        camera = camera.displayed(connected: false)
        if stop != nil { speechCoordinator.handleGPSLost() }
        stop?.ride.distanceMiles = .unavailable(reason: "GPS unavailable")
        stop?.walk?.distanceMiles = .unavailable(reason: "GPS unavailable")
        stop?.ride.turn = .unavailable(reason: "GPS unavailable")
        stop?.walk?.turn = .unavailable(reason: "GPS unavailable")
    }

    var showPosition: Bool {
        guard case .measured(let stamp) = camera.provenance else { return false }
        return camera.value?.target.isValid == true && abs(stamp.timeIntervalSinceNow) < 30
    }

    var riderPosition: GeoCoordinate? { showPosition ? camera.live?.target : nil }

    var overviewCamera: GoogleMapBridgeView.Camera {
        .init(target: camera.value?.target ?? trackingCamera.target, zoom: DesignSystem.MapStyle.zoom, tilt: 0)
    }

    var trackingCamera: GoogleMapBridgeView.Camera {
        if let current = camera.value, current.target.isValid {
            let speed = data.telemetry.speedMPH.live ?? 0
            let pose = cameraController.pose(
                rider: current.target,
                speedMPH: speed,
                distanceToTurnMeters: nil,
                isWalkingLeg: stop?.walking == true,
                isNavigating: stop != nil
            )
            return .init(
                target: pose.center,
                bearing: pose.bearing,
                zoom: pose.googleZoom,
                tilt: pose.pitch,
                appleDistance: pose.appleDistance
            )
        }
        // Campus overview only. Never present a fallback coordinate as rider position.
        return .init(target: stop?.rack.coordinate ?? GeoCoordinate(latitude: 30.6151563, longitude: -96.3428973))
    }
}

extension DataProvenance {
    var hudLabel: String {
        isStale ? "Last known" : label
    }
}

extension CockpitRide {
    /// Save only a measured ride, never a quick visit to the cockpit or stationary GPS drift.
    func finishRecording(in container: ModelContainer, at date: Date = .now, completed: Bool = true) {
        guard let tracker = liveTracker, tracker.isTracking else { return }
        let actual = tracker.stopTracking(at: date)
        defer { predictedTrip = .unavailable(reason: "Free ride"); routeEnergyProfile = nil }
        guard let start = tracker.startedAt, tracker.totalDistanceMeters >= 50,
              let first = tracker.samples.first,
              tracker.samples.contains(where: {
                  ($0.speedMPH.live ?? 0) > 0 || first.coordinate.distance(to: $0.coordinate) >= 50
              }) else { return }
        let predicted = completed ? predictedTrip : TripMetrics.unavailable(reason: "Route ended early")
        let record = TripRecord(rideStartedAt: start, predicted: predicted, actual: actual,
                                hashedSegmentIDs: tracker.observations.ids,
                                rideMode: tracker.observations.mode ?? .unavailable(reason: "No measured riding mode"),
                                context: TripContext(planID: guidanceID))
        record.distanceMiles = tracker.distanceMiles
        let context = ModelContext(container)
        context.insert(record)
        do {
            try context.save()
            historyError = nil
        } catch {
            historyError = "Couldn’t save this ride. Check available iPhone storage."
            return
        }
        let replaySamples: [RideReplaySample] = tracker.samples.enumerated().map { idx, s in
            RideReplaySample(
                index: idx,
                timestamp: s.timestamp,
                elapsedSeconds: max(0, s.timestamp.timeIntervalSince(start)),
                latitude: s.coordinate.latitude,
                longitude: s.coordinate.longitude,
                speedMPH: s.speedMPH.value ?? 0,
                powerWatts: s.powerWatts.value ?? 0,
                voltageVolts: s.batteryVoltage.value ?? 0,
                gradePercent: 0,
                batteryPercent: s.socPercent.value
            )
        }
        TripReplayCodec.saveSamples(replaySamples, for: record.id)
        if let roughness = motionMonitor.consumeSegmentRoughness(), !record.hashedSegmentIDs.isEmpty {
            let store = SegmentPerformanceStore(modelContext: context)
            for hash in Set(record.hashedSegmentIDs) {
                store.observeRoughness(segmentHash: hash, at: date, timeZone: .current, score: roughness)
            }
            try? context.save()
        }
        if arrivedAtFinalStop || stop != nil {
            showParkAndLockSheet = true
        }
        pendingRideSummary = RideSummary(
            id: record.id,
            startedAt: start,
            endedAt: date,
            distanceMiles: tracker.distanceMiles,
            startSoCPercent: tracker.baselineSoC,
            endSoCPercent: actual.arrivalSoCPercent,
            energyWh: actual.energyWh,
            comparison: RideComparison(record),
            route: tracker.samples.map(\.coordinate).filter(\.isValid)
        )
        guard completed, tracker.observations.mode != nil else { return }
        let learning = IntelligenceCoordinator(modelContext: context, observedSpeeds: tracker.observations.speeds)
        let result = learning.processCompletedRide(record, batteryLog: batteryLog)
        guard result.eligibility == .eligible else { return }
        do { try context.save() } catch {
            historyError = "Ride saved. Couldn’t update your riding profile."
        }
        refreshEnergyProfile(in: context)
    }

    func refreshEnergyProfile(in context: ModelContext) {
        let profile = (try? context.fetch(FetchDescriptor<IntelligenceProfile>()))?.first
        let records = (try? context.fetch(FetchDescriptor<TripRecord>(sortBy: [SortDescriptor(\.rideStartedAt, order: .reverse)]))) ?? []
        energyBaselines = profile?.energyBaselines ?? EnergyBaselines()
        learnedCapacityWh = profile?.usableCapacityWh ?? .unavailable(reason: "No learned capacity")
        let nextReserve = EnergyPredictor.resolvedReservePercent(profile: profile, recentRecords: records)
        if data.reserve != nextReserve { data.reserve = nextReserve }
        refreshLiveRange()
    }

    func refreshLiveRange() {
        let nextRange: ProvenancedValue<ParkedSnapshot.Band>
        if !data.connected || data.telemetry.isScooterAwake.live != true {
            nextRange = .unavailable(reason: "Connect and wake scooter for live range")
        } else {
            let mode = data.telemetry.rideMode.displayed(connected: data.connected)
            let rate = mode.value.map { energyBaselines[$0] } ?? .unavailable(reason: "Ride mode unavailable")
            let bands = EnergyPredictor.rangeBands(
                charge: data.telemetry.stateOfChargePercent.displayed(connected: data.connected),
                reserve: data.reserve,
                capacity: EnergyPredictor.resolvedCapacityWh(learned: learnedCapacityWh),
                whPerMile: rate,
                mode: mode
            )
            nextRange = bands.map { .init(optimistic: $0.optimistic, realistic: $0.realistic, conservative: $0.conservative) }
        }
        if data.range != nextRange {
            var next = data
            if let band = data.range.value { next.lastRange = .stale(band, lastMeasured: .now) }
            next.range = nextRange
            data = next
        }
    }
}
