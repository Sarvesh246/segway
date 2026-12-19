import CoreLocation
import Foundation

@MainActor
protocol TripPositioning: AnyObject {
    func origin() async throws -> GeoCoordinate
    func track(_ update: ((GeoCoordinate, Date, Double, Double) -> Void)?, failure: (() -> Void)?)
}

@MainActor
final class TripLocation: NSObject, TripPositioning, @preconcurrency CLLocationManagerDelegate {
    private let location = CLLocationManager()
    private var update: ((GeoCoordinate, Date, Double, Double) -> Void)?
    private var failure: (() -> Void)?
    var onHeading: ((Double) -> Void)?
    /// Off for passive map browsing, which must not keep GPS running in the background.
    var backgroundUpdates = true
    /// Metres. Applies to one-off lookups only; live tracking keeps the strict limit.
    var requiredAccuracy: CLLocationAccuracy = 50
    var lookupTimeout: Duration = .seconds(20)
    private var lastDelivered: Date?
    private var pending: CheckedContinuation<GeoCoordinate, Error>?
    private var expiry: Task<Void, Never>?
    private var timeout: Task<Void, Never>?

    var authorizationStatus: CLAuthorizationStatus { location.authorizationStatus }
    var allowsBackgroundLocationUpdates: Bool { location.allowsBackgroundLocationUpdates }
    var isDenied: Bool {
        authorizationStatus == .denied || authorizationStatus == .restricted
    }

    override init() {
        super.init()
        location.delegate = self
        location.desiredAccuracy = kCLLocationAccuracyBest
    }

    func origin() async throws -> GeoCoordinate {
        if location.authorizationStatus == .authorizedAlways || location.authorizationStatus == .authorizedWhenInUse,
           let fix = location.location, Self.valid(fix, within: requiredAccuracy) { return point(fix) }
        guard pending == nil else { throw TripSources.Missing("Location request in progress.") }
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: self?.lookupTimeout ?? .seconds(20)) } catch { return }
                self?.fail()
            }
            if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
            else { locationManagerDidChangeAuthorization(location) }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            if let update {
                if let fix = manager.location, Self.validForTracking(fix) {
                    lastDelivered = fix.timestamp
                    update(point(fix), fix.timestamp, fix.course, fix.horizontalAccuracy)
                    expire(after: fix.timestamp)
                }
                location.allowsBackgroundLocationUpdates = backgroundUpdates
                location.pausesLocationUpdatesAutomatically = !backgroundUpdates
                manager.startUpdatingLocation()
                if CLLocationManager.headingAvailable() {
                    manager.headingFilter = 3
                    manager.startUpdatingHeading()
                }
            } else if pending != nil {
                manager.requestLocation()
            }
        case .restricted, .denied: fail()
        default: break
        }
    }

    private func fail() {
        timeout?.cancel()
        pending?.resume(throwing: TripSources.Missing("No recent GPS fix. Check location access and try again."))
        pending = nil
        failure?()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        guard heading >= 0, newHeading.headingAccuracy >= 0 else { return }
        onHeading?(heading)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // A momentary lack of a fix recovers by itself; the 30 s expiry covers real loss.
        if (error as? CLError)?.code == .locationUnknown, update != nil { return }
        fail()
    }

    static func valid(_ fix: CLLocation, within accuracy: CLLocationAccuracy = 50) -> Bool {
        fix.horizontalAccuracy >= 0 && fix.horizontalAccuracy <= accuracy &&
        abs(fix.timestamp.timeIntervalSinceNow) < 30 && CLLocationCoordinate2DIsValid(fix.coordinate)
    }

    static func validForTracking(_ fix: CLLocation) -> Bool {
        valid(fix) && fix.horizontalAccuracy <= LiveTripTracker.maxHorizontalAccuracyMeters
    }

    private func point(_ fix: CLLocation) -> GeoCoordinate {
        .init(latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let fix = locations.last, Self.valid(fix, within: update == nil ? requiredAccuracy : 50),
              lastDelivered.map({ fix.timestamp >= $0 }) ?? true else { return }
        lastDelivered = fix.timestamp
        let here = point(fix)
        timeout?.cancel()
        pending?.resume(returning: here)
        pending = nil
        guard Self.validForTracking(fix) else { return }
        update?(here, fix.timestamp, fix.course, fix.horizontalAccuracy)
        expire(after: fix.timestamp)
    }

    private func expire(after stamp: Date) {
        expiry?.cancel()
        guard update != nil else { return }
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, 30 + stamp.timeIntervalSinceNow))) }
            catch { return }
            self?.failure?()
        }
    }

    func track(_ update: ((GeoCoordinate, Date, Double, Double) -> Void)?, failure: (() -> Void)?) {
        expiry?.cancel()
        lastDelivered = nil
        self.update = update
        self.failure = failure
        if update == nil {
            timeout?.cancel()
            pending?.resume(throwing: CancellationError())
            pending = nil
            location.allowsBackgroundLocationUpdates = false
            location.pausesLocationUpdatesAutomatically = true
            location.stopUpdatingLocation()
            location.stopUpdatingHeading()
        }
        else if location.authorizationStatus == .notDetermined { location.requestWhenInUseAuthorization() }
        else { locationManagerDidChangeAuthorization(location) }
    }
}
