import Foundation

/// Where the rider is, and how much that answer can be trusted.
struct CopilotOrigin: Equatable, Sendable {
    enum Source: String, Sendable {
        case liveGPS = "phone_gps"
        case lastKnown = "last_known_phone_fix"
        case parkedScooter = "parked_scooter_spot"
    }
    let coordinate: GeoCoordinate
    let source: Source
}

struct CurrentLocationResult: Codable, Equatable, Sendable {
    let available: Bool
    let latitude: Double?
    let longitude: Double?
    let source: String?
    let note: String?
}

extension CopilotToolHandlers {
    /// The map only publishes a position while it is open, so ask the phone directly otherwise.
    func resolveOrigin() async -> CopilotOrigin? {
        if let here = ride.riderPosition { return .init(coordinate: here, source: .liveGPS) }
        if let location {
            do {
                return .init(coordinate: try await location.origin(), source: .liveGPS)
            } catch {
                locationProblem = error.localizedDescription
            }
        }
        if let last = ride.camera.value?.target, last.isValid {
            return .init(coordinate: last, source: .lastKnown)
        }
        if let spot = ride.data.parking?.coordinate, spot.isValid {
            return .init(coordinate: spot, source: .parkedScooter)
        }
        return nil
    }

    func currentOrigin() async -> GeoCoordinate? {
        await resolveOrigin()?.coordinate
    }

    func getCurrentLocation() async -> CurrentLocationResult {
        guard let origin = await resolveOrigin() else {
            return CurrentLocationResult(available: false, latitude: nil, longitude: nil, source: nil,
                                         note: locationProblem ?? "Current location is unavailable.")
        }
        return CurrentLocationResult(available: true, latitude: origin.coordinate.latitude,
                                     longitude: origin.coordinate.longitude,
                                     source: origin.source.rawValue, note: nil)
    }

    /// Current state sent with every question, so the model never has to guess what the phone knows.
    func contextSummary(now: Date = .now) async -> String {
        let place = await getCurrentLocation()
        let status = getScooterStatus()
        let range = getPersonalizedRange(PersonalizedRangeArgs(mode: nil, reserve_pct: nil))
        var lines = ["Local time: \(now.formatted(date: .complete, time: .shortened))"]
        if let latitude = place.latitude, let longitude = place.longitude, let source = place.source {
            lines.append("Rider location (\(source)): \(latitude), \(longitude)")
        } else {
            lines.append("Rider location: unavailable. \(place.note ?? "")")
        }
        lines.append("Scooter connected: \(status.connected). Powered on: \(!ride.needsWake).")
        lines.append("Battery percent: \(Self.describe(status.socPercent))")
        lines.append("Ride mode: \(status.rideMode.value ?? "unavailable")")
        lines.append("Typical range miles: \(Self.describe(range.realisticMiles))")
        lines.append("Cautious range miles: \(Self.describe(range.conservativeMiles))")
        lines.append("Best-case range miles: \(Self.describe(range.optimisticMiles))")
        let t = ride.data.telemetry
        if let locked = t.isLocked.displayed(connected: ride.data.connected).value {
            lines.append("Locked: \(locked)")
        }
        if let lights = t.ambient.enabled.displayed(connected: ride.data.connected).value {
            lines.append("Deck lights on: \(lights)")
        }
        lines.append("Route guidance running: \(ride.guidanceID != nil)")
        lines.append("Units: \(usesMetric ? "kilometers" : "miles")")
        lines += situationLines()
        if let spot = ride.data.parking {
            lines.append("Saved parking spot: \(spot.title) at \(spot.coordinate.latitude), \(spot.coordinate.longitude)")
        }
        return lines.joined(separator: "\n")
    }

    private static func describe(_ reading: ProvenancedDTO<Double>) -> String {
        guard let value = reading.value else { return "unavailable" }
        let kind = reading.provenance == "stale" ? "last known" : reading.provenance
        return String(format: "%.1f (%@)", value, kind)
    }
}
