import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class ProximityManager {
    private static let autoParkMatchRadiusMeters: Double = 25
    private static let unlockCooldownSeconds: TimeInterval = 10
    /// An RSSI average older than this says nothing about where the rider is now.
    private static let rssiLifetimeSeconds: TimeInterval = 10

    let windowSize: Int
    private var _targetDistanceMeters: Double
    var targetDistanceMeters: Double {
        get { _targetDistanceMeters }
        set {
            let clamped = min(5.0, max(0.5, newValue))
            if clamped != _targetDistanceMeters { _targetDistanceMeters = clamped }
        }
    }
    var txPowerAt1mDBm: Double
    var pathLossExponent: Double

    private var rssiWindow: [Int] = []
    private var lastSampleAt: Date?
    private var lastUnlockTriggeredAt: Date?

    private(set) var filteredRSSI: ProvenancedValue<Double> = .unavailable(reason: "No RSSI samples")
    private(set) var lastAutoParkedSpot: ParkedCardItem?
    private(set) var lastPhotoError: String?

    var unlockThresholdDBm: Double {
        txPowerAt1mDBm - 10.0 * pathLossExponent * log10(max(0.5, targetDistanceMeters))
    }

    var isWithinUnlockRange: Bool {
        guard let avg = filteredRSSI.live else { return false }
        return avg >= unlockThresholdDBm
    }

    init(
        windowSize: Int = 5,
        targetDistanceMeters: Double = 1.0,
        txPowerAt1mDBm: Double = -59.0,
        pathLossExponent: Double = 2.2
    ) {
        self.windowSize = max(1, min(20, windowSize))
        self._targetDistanceMeters = min(5.0, max(0.5, targetDistanceMeters))
        self.txPowerAt1mDBm = txPowerAt1mDBm
        self.pathLossExponent = max(1.0, pathLossExponent)
    }

    func ingestRSSI(_ rssi: Int, at date: Date = .now) {
        // CoreBluetooth reports 127 when RSSI is unavailable.
        guard rssi != 127, (-120...0).contains(rssi) else { return }
        if let lastSampleAt, date.timeIntervalSince(lastSampleAt) > Self.rssiLifetimeSeconds {
            rssiWindow.removeAll()
        }
        lastSampleAt = date
        rssiWindow.append(rssi)
        if rssiWindow.count > windowSize {
            rssiWindow.removeFirst(rssiWindow.count - windowSize)
        }
        let average = Double(rssiWindow.reduce(0, +)) / Double(rssiWindow.count)
        filteredRSSI = .measured(average, at: date)
    }

    func shouldTriggerUnlock(
        enabled: Bool,
        isLocked: Bool?,
        isMoving: Bool,
        now: Date = .now
    ) -> Bool {
        guard enabled, isLocked == true, !isMoving, isWithinUnlockRange else { return false }
        guard let lastSampleAt, abs(now.timeIntervalSince(lastSampleAt)) <= Self.rssiLifetimeSeconds else { return false }
        if let lastUnlockTriggeredAt,
           now.timeIntervalSince(lastUnlockTriggeredAt) < Self.unlockCooldownSeconds {
            return false
        }
        return true
    }

    func markUnlockDispatched(at date: Date = .now) {
        lastUnlockTriggeredAt = date
    }

    func resetRSSI(reason: String = "BLE offline") {
        rssiWindow.removeAll()
        lastSampleAt = nil
        if case .measured(let measuredAt) = filteredRSSI.provenance, let value = filteredRSSI.value {
            filteredRSSI = .stale(value, lastMeasured: measuredAt)
        } else {
            filteredRSSI = .unavailable(reason: reason)
        }
    }

    @discardableResult
    func recordDisconnectAutoPark(
        wasConnected: Bool,
        lastCoordinate: GeoCoordinate?,
        at date: Date = .now,
        ride: CockpitRide?,
        repository: ParkingRepository? = nil
    ) -> ParkedCardItem? {
        resetRSSI()
        guard wasConnected, let coordinate = lastCoordinate, coordinate.isValid else { return nil }

        let lockReading = ride?.data.telemetry.isLocked.displayed(connected: false)
            ?? .unavailable(reason: "Lock state unavailable")
        var spotID = "autopark-\(UUID().uuidString)"
        var title = "Parked E3 Pro"
        var source: ParkingSource = .user
        var zoneRule: ParkingZoneRule = .unknown

        if let repository {
            if let nearest = try? repository.recommendRacks(near: coordinate).first(where: {
                $0.spot.coordinate.distance(to: coordinate) <= Self.autoParkMatchRadiusMeters
            }) {
                spotID = nearest.spot.id
                title = nearest.spot.name ?? nearest.spot.nearbyBuildingKey ?? "Bike Rack"
                source = nearest.spot.source
                zoneRule = nearest.spot.zoneRule
            }
        }

        let item = ParkedCardItem(
            id: spotID,
            title: title,
            coordinate: coordinate,
            source: source,
            parkedAt: .measured(date, at: date),
            isLocked: lockReading,
            walkDuration: .unavailable(reason: "Walk estimate pending"),
            localPhotoFilename: nil,
            zoneRule: zoneRule
        )
        lastPhotoError = nil
        ride?.data.photo = nil
        lastAutoParkedSpot = item
        ride?.data.parking = item
        return item
    }

    func restorePhoto(for card: ParkedCardItem, repository: ParkingRepository, ride: CockpitRide) {
        guard card.localPhotoFilename != nil, let data = (try? repository.rack(id: card.id))?.localPhotoData else { return }
        ride.data.photo = UIImage(data: data)
    }

    func attachRackPhoto(
        _ data: Data,
        filename: String = "rack-photo.jpg",
        to rackID: String,
        repository: ParkingRepository,
        ride: CockpitRide? = nil
    ) throws {
        lastPhotoError = nil
        do {
            let current = ride?.data.parking
            let coordinate = current?.id == rackID && rackID.hasPrefix("autopark-") ? current?.coordinate : nil
            let savedID = try repository.attachPhoto(data, filename: filename, to: rackID, parkedAt: coordinate)
            if current?.id == rackID {
                ride?.data.parking?.id = savedID
                ride?.data.parking?.localPhotoFilename = (filename as NSString).lastPathComponent
                ride?.data.photo = UIImage(data: data)
                lastAutoParkedSpot = ride?.data.parking
            }
        } catch {
            lastPhotoError = "Couldn't save rack photo."
            throw error
        }
    }
}
