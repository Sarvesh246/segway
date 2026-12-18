import CoreLocation
import Foundation
import Observation
import SwiftData

@MainActor
@Observable
final class MapLiveSession {
    private let location = TripLocation()
    let overview = NavigationCameraController()
    private var isTracking = false
    private var hasCenteredOnGPS = false
    private var lastRefreshKey: String?

    private var loadedSeed = false
    private var lastRackOrigin: GeoCoordinate?
    private(set) var nearbyRacks: [StopNode] = []

    func loadRacks(near point: GeoCoordinate?, container: ModelContainer) {
        guard let point else { nearbyRacks = []; lastRackOrigin = nil; return }
        if let lastRackOrigin, lastRackOrigin.distance(to: point) < 60 { return }
        lastRackOrigin = point
        let repository = ParkingRepository(container: container)
        if !loadedSeed { loadedSeed = (try? repository.importBundledSeed()) != nil }
        let nearby = (try? repository.recommendRacks(near: point)) ?? []
        let eligible = nearby.filter {
            $0.spot.zoneRule != .noRide && $0.spot.parkingRestriction != .conditional
        }
        var pins: [StopNode] = []
        for rack in eligible {
            guard rack.distanceMeters >= 40 else { continue }
            guard !pins.contains(where: { $0.coordinate.distance(to: rack.spot.coordinate) < 90 }) else { continue }
            let title = rack.spot.name ?? "Bike rack"
            let label = rack.spot.zoneRule == .dismount ? title + " · Dismount" : title
            pins.append(StopNode(title: label, coordinate: rack.spot.coordinate))
            if pins.count == 6 { break }
        }
        nearbyRacks = pins
    }

    private(set) var recenterCount = 0
    private(set) var locationDenied = false

    func start(ride: CockpitRide) {
        locationDenied = location.isDenied
        guard ride.guidanceID == nil, ride.liveTracker?.isTracking != true else { return }
        if !isTracking {
            hasCenteredOnGPS = false
            ride.camera = ride.camera.displayed(connected: false)
        }
        isTracking = true
        location.backgroundUpdates = false
        location.onHeading = { [weak ride] heading in
            guard let ride else { return }
            ride.cameraController.updateHeading(
                gpsCourse: -1,
                compassHeading: heading,
                speedMPH: ride.data.telemetry.speedMPH.live ?? 0
            )
        }
        location.track({ [weak self, weak ride] here, date, course, _ in
            guard let self, let ride else { return }
            self.locationDenied = false
            ride.cameraController.updateHeading(
                gpsCourse: course,
                compassHeading: nil,
                speedMPH: ride.data.telemetry.speedMPH.live ?? 0
            )
            ride.camera = .measured(.init(target: here, bearing: max(0, course)), at: date)
            if !self.hasCenteredOnGPS, self.overview.isAutoFollowing, here.isValid {
                self.hasCenteredOnGPS = true
                self.recenterCount += 1
            }
        }, failure: { [weak self, weak ride] in
            guard let self, let ride else { return }
            self.locationDenied = self.location.isDenied
            ride.camera = ride.camera.displayed(connected: false)
            if ride.camera.value == nil || self.locationDenied {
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
        overview.recenter()
        if !ride.showPosition || !isTracking {
            hasCenteredOnGPS = false
            start(ride: ride)
        }
        recenterCount += 1
    }

    func refreshPermission(ride: CockpitRide) {
        locationDenied = location.isDenied
        if locationDenied { ride.camera = .unavailable(reason: "Location access off") }
        else { start(ride: ride) }
    }

    func refreshToken(ride: CockpitRide, templates: [TripTemplate], sdkActive: Bool) -> String {
        let connected = ride.data.connected ? 1 : 0
        let awake = ride.data.telemetry.isScooterAwake.live.map { $0 ? 1 : 0 } ?? -1
        let soc = ride.data.telemetry.stateOfChargePercent.live.map { Int($0.rounded()) } ?? -1
        let mode = ride.data.telemetry.rideMode.live?.rawValue ?? "none"
        let origin = ride.riderPosition
        let lat = origin.map { Int(($0.latitude * 1_000).rounded()) } ?? 0
        let lon = origin.map { Int(($0.longitude * 1_000).rounded()) } ?? 0
        return "\(origin != nil):\(connected):\(awake):\(soc):\(mode):\(lat),\(lon):\(templates.count):\(sdkActive ? 1 : 0)"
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
