import CoreLocation
import Foundation
import Observation

@MainActor
@Observable
final class MapLiveSession {
    private let location = TripLocation()
    private var isTracking = false
    private var hasCenteredOnGPS = false
    private var lastRefreshKey: String?

    private(set) var recenterCount = 0
    private(set) var locationDenied = false

    func start(ride: CockpitRide) {
        locationDenied = location.isDenied
        guard ride.guidanceID == nil, ride.liveTracker?.isTracking != true else { return }
        isTracking = true
        location.track({ [weak self, weak ride] here, date, course, _ in
            guard let self, let ride else { return }
            self.locationDenied = false
            ride.camera = .measured(.init(target: here, bearing: max(0, course)), at: date)
            if !self.hasCenteredOnGPS, here.isValid {
                self.hasCenteredOnGPS = true
                self.recenterCount += 1
            }
        }, failure: { [weak self, weak ride] in
            guard let self, let ride else { return }
            self.locationDenied = self.location.isDenied
            if ride.camera.live == nil {
                ride.camera = .unavailable(reason: self.locationDenied ? "Location access off" : "Waiting for GPS fix")
            }
        })
    }

    func stop() {
        guard isTracking else { return }
        isTracking = false
        location.track(nil, failure: nil)
    }

    func recenter(ride: CockpitRide) {
        if !isTracking { start(ride: ride) }
        recenterCount += 1
    }

    func refreshPermission(ride: CockpitRide) {
        locationDenied = location.isDenied
        if !locationDenied { start(ride: ride) }
    }

    func refreshToken(ride: CockpitRide, templates: [TripTemplate], sdkActive: Bool) -> String {
        let connected = ride.data.connected ? 1 : 0
        let awake = ride.data.telemetry.isScooterAwake.live.map { $0 ? 1 : 0 } ?? -1
        let soc = ride.data.telemetry.stateOfChargePercent.live.map { Int($0.rounded()) } ?? -1
        let mode = ride.data.telemetry.rideMode.live?.rawValue ?? "none"
        let origin = ride.camera.value?.target
        let lat = origin.map { Int(($0.latitude * 1_000).rounded()) } ?? 0
        let lon = origin.map { Int(($0.longitude * 1_000).rounded()) } ?? 0
        return "\(connected):\(awake):\(soc):\(mode):\(lat),\(lon):\(templates.count):\(sdkActive ? 1 : 0)"
    }

    func syncReachability(
        host: Stage6PlanningHost,
        ride: CockpitRide,
        templates: [TripTemplate],
        profile: IntelligenceProfile?,
        sdkActive: Bool
    ) async {
        await host.launchIfNeeded(
            ride: ride,
            templates: templates,
            profile: profile,
            apiKey: MapsConfiguration.key
        )
        let token = refreshToken(ride: ride, templates: templates, sdkActive: sdkActive)
        guard token != lastRefreshKey else { return }
        lastRefreshKey = token
        await host.refreshReachability(ride: ride, profile: profile)
    }
}
