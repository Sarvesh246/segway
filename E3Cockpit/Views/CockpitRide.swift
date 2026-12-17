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

    var batteryLog = BatteryLog()
    var webhookStatus: String?
    var data = ParkedSnapshot() {
        didSet {
            batteryLog.record(data.telemetry, connected: data.connected,
                              pluggedIn: data.charging?.pluggedIn.live, watts: watts)
        }
    }
    let planning = TripPlanning()
    let copilot = CopilotSession()
    let proximity = ProximityManager()
    let chargingGuard = ChargingGuardService()
    let automation = VehicleAutomationService()
    var historyError: String?
    var predictedTrip = TripMetrics.unavailable(reason: "Free ride")
    var liveTracker: LiveTripTracker?
    var camera: ProvenancedValue<GoogleMapBridgeView.Camera> = .unavailable(reason: "No location")
    var stop: CockpitStop?
    var nativeRoute = false
    var guidanceID: UUID?
    var hasNext = false
    /// Combined motor/controller severity from the telemetry engine.
    var thermal: ProvenancedValue<Thermal> = .unavailable(reason: "No thermal assessment")
    /// Set by the telemetry adapter once the source's current convention is known.
    var positiveMeansDraw: Bool?
    var send: ((ParkedAction) -> Void)?
    var navigate: ((RouteAction) -> Void)?

    var autoActivate: Bool {
        let speed = data.telemetry.speedMPH.displayed(connected: data.connected)
        return !speed.provenance.isStale && (speed.value ?? 0) > 2
    }

    var watts: ProvenancedValue<Double> {
        guard let positiveMeansDraw else { return .unavailable(reason: "Unknown power direction") }
        return data.telemetry.powerWatts.displayed(connected: data.connected)
            .map { positiveMeansDraw ? $0 : -$0 }
    }

    var headlight: Bool? { data.connected ? data.telemetry.isHeadlightOn.live : nil }

    var showPosition: Bool {
        guard case .measured(let stamp) = camera.provenance else { return false }
        return camera.value?.target.isValid == true && abs(stamp.timeIntervalSinceNow) < 30
    }

    var trackingCamera: GoogleMapBridgeView.Camera {
        if var current = camera.value, current.target.isValid {
            current.tilt = DesignSystem.HUD.tilt
            return current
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
    func finishRecording(in container: ModelContainer, at date: Date = .now) {
        guard let tracker = liveTracker, tracker.isTracking else { return }
        let actual = tracker.stopTracking(at: date)
        defer { predictedTrip = .unavailable(reason: "Free ride") }
        guard let start = tracker.startedAt, tracker.totalDistanceMeters >= 50,
              let first = tracker.samples.first,
              tracker.samples.contains(where: {
                  ($0.speedMPH.live ?? 0) > 0 || first.coordinate.distance(to: $0.coordinate) >= 50
              }) else { return }
        let record = TripRecord(rideStartedAt: start, predicted: predictedTrip, actual: actual,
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
        guard tracker.observations.mode != nil else { return }
        let learning = IntelligenceCoordinator(modelContext: context, observedSpeeds: tracker.observations.speeds)
        let result = learning.processCompletedRide(record, batteryLog: batteryLog)
        guard result.eligibility == .eligible else { return }
        do { try context.save() } catch {
            historyError = "Ride saved. Couldn’t update your riding profile."
        }
    }
}
