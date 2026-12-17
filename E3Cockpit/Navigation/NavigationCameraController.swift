import CoreLocation
import Foundation
import Observation

/// Shared adaptive 3D chase-camera controller for both Apple Maps (MKMapCamera) and Google Maps (GMSCameraPosition).
@MainActor
@Observable
final class NavigationCameraController {
    struct CameraPose: Equatable, Sendable {
        var center: GeoCoordinate
        var bearing: Double
        var pitch: Double
        var appleDistance: Double
        var googleZoom: Float
    }

    private(set) var isAutoFollowing = true
    private(set) var smoothedHeading: Double = 0
    private var hasHeading = false

    func pauseAutoFollow() {
        isAutoFollowing = false
    }

    func recenter() {
        isAutoFollowing = true
    }

    func updateHeading(gpsCourse: Double, compassHeading: Double?, speedMPH: Double) {
        let raw: Double?
        if speedMPH >= 3.0, gpsCourse >= 0, gpsCourse.isFinite {
            raw = gpsCourse.truncatingRemainder(dividingBy: 360)
        } else if let compass = compassHeading, compass >= 0, compass.isFinite {
            raw = compass.truncatingRemainder(dividingBy: 360)
        } else if gpsCourse >= 0, gpsCourse.isFinite {
            raw = gpsCourse.truncatingRemainder(dividingBy: 360)
        } else {
            raw = nil
        }
        guard let target = raw else { return }
        if !hasHeading {
            smoothedHeading = target < 0 ? target + 360 : target
            hasHeading = true
            return
        }
        let normalizedTarget = target < 0 ? target + 360 : target
        let delta = ((normalizedTarget - smoothedHeading + 540).truncatingRemainder(dividingBy: 360)) - 180
        let alpha = speedMPH >= 3.0 ? 0.28 : 0.20
        var next = (smoothedHeading + alpha * delta).truncatingRemainder(dividingBy: 360)
        if next < 0 { next += 360 }
        smoothedHeading = next
    }

    func pose(
        rider: GeoCoordinate,
        speedMPH: Double,
        distanceToTurnMeters: Double?,
        isWalkingLeg: Bool,
        isNavigating: Bool
    ) -> CameraPose {
        let heading = hasHeading ? smoothedHeading : 0
        let nearTurn = isWalkingLeg || (distanceToTurnMeters.map { $0 <= 80 } ?? false)
        let clampedSpeed = max(0, min(22, speedMPH))

        let pitch: Double
        let appleDistance: Double
        let googleZoom: Float
        let lookAheadMeters: Double

        if nearTurn {
            pitch = 52
            appleDistance = 180
            googleZoom = 19.0
            lookAheadMeters = 35
        } else if clampedSpeed >= 12 {
            pitch = 60
            let t = min(1, (clampedSpeed - 12) / 8)
            appleDistance = 320 + t * 100
            googleZoom = Float(17.8 - t * 0.6)
            lookAheadMeters = 48 + t * 12
        } else if isNavigating {
            pitch = 58
            let t = clampedSpeed / 12
            appleDistance = 240 + t * 80
            googleZoom = Float(18.2 - t * 0.4)
            lookAheadMeters = 38 + t * 10
        } else {
            pitch = 58
            appleDistance = 300
            googleZoom = 17.6
            lookAheadMeters = 35
        }

        let target = rider.isValid ? rider.offset(meters: lookAheadMeters, bearingDegrees: heading) : rider
        return CameraPose(
            center: target,
            bearing: heading,
            pitch: pitch,
            appleDistance: appleDistance,
            googleZoom: googleZoom
        )
    }
}

extension GeoCoordinate {
    func offset(meters: Double, bearingDegrees: Double) -> GeoCoordinate {
        guard isValid, meters > 0 else { return self }
        let earthRadius = 6_371_000.0
        let angular = meters / earthRadius
        let bearing = bearingDegrees * .pi / 180
        let lat1 = latitude * .pi / 180
        let lon1 = longitude * .pi / 180

        let lat2 = asin(sin(lat1) * cos(angular) + cos(lat1) * sin(angular) * cos(bearing))
        let lon2 = lon1 + atan2(
            sin(bearing) * sin(angular) * cos(lat1),
            cos(angular) - sin(lat1) * sin(lat2)
        )
        return GeoCoordinate(latitude: lat2 * 180 / .pi, longitude: lon2 * 180 / .pi)
    }
}
