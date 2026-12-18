import Foundation
import SwiftData

struct RackOverheadEstimate: Equatable, Sendable {
    let spotID: String
    let lockDuration: P3<TimeInterval>
    let walkDuration: P3<TimeInterval>
    let selectionCount: Int
}

struct FasterRackAlert: Equatable, Sendable {
    let currentSpotID: String
    let suggestedSpotID: String
    let suggestedSpotName: String
    let timeSavedSeconds: TimeInterval
    let reason: String
}

struct ParkingIntelligenceModel: Sendable {
    static let emaAlpha = 0.25
    static let outlierSigmaLimit = 2.5
    static let minGatingSamples = 5
    static let maxOverheadSeconds = 600.0
    static let favoriteBonusSeconds = 45.0
    static let defaultLockSeconds = 45.0
    static let defaultWalkSeconds = 120.0
    static let fasterRackThresholdSeconds = 30.0

    @discardableResult
    func observeParking(spot: ParkingSpot, lockSeconds: Double?, walkSeconds: Double?) -> Bool {
        var lockEstimate: P3<TimeInterval> = .unavailable(reason: "Lock duration not tracked")
        var lockVariance = 0.0
        var walkVariance = 0.0
        return observeParking(
            spot: spot,
            lockSeconds: lockSeconds,
            walkSeconds: walkSeconds,
            lockDuration: &lockEstimate,
            lockVariance: &lockVariance,
            walkVariance: &walkVariance
        )
    }

    @discardableResult
    func observeParking(
        spot: ParkingSpot,
        lockSeconds: Double?,
        walkSeconds: Double?,
        lockDuration: inout P3<TimeInterval>,
        lockVariance: inout Double,
        walkVariance: inout Double
    ) -> Bool {
        var anyObserved = false
        var allAccepted = true

        if let walk = walkSeconds {
            anyObserved = true
            if walk.isFinite, walk >= 0 {
                let clamped = min(walk, Self.maxOverheadSeconds)
                var current = spot.estimatedWalkDuration
                if applyGatedEMA(observation: clamped, current: &current, variance: &walkVariance) {
                    spot.estimatedWalkDuration = current
                } else {
                    allAccepted = false
                }
            } else {
                allAccepted = false
            }
        }

        if let lock = lockSeconds {
            anyObserved = true
            if lock.isFinite, lock >= 0 {
                let clamped = min(lock, Self.maxOverheadSeconds)
                if !applyGatedEMA(observation: clamped, current: &lockDuration, variance: &lockVariance) {
                    allAccepted = false
                }
            } else {
                allAccepted = false
            }
        }

        return anyObserved && allAccepted
    }

    func rankScore(
        for spot: ParkingSpot,
        walkSeconds: Double,
        lockSeconds: Double,
        weights: TripTradeOffWeights
    ) -> Double {
        guard spot.parkingRestriction != .prohibited, spot.isHidden != true else {
            return .infinity
        }
        let wWalk = max(0.0, weights.walking ?? 0.25)
        let wTravel = max(0.0, weights.travelTime ?? 0.25)
        let favBonus = (spot.buildingFavoriteKey?.isEmpty == false) ? Self.favoriteBonusSeconds : 0.0
        return wWalk * max(0.0, walkSeconds) + wTravel * max(0.0, lockSeconds) - favBonus
    }

    func favoriteRacks(for destinationKey: String, in spots: [ParkingSpot]) -> [ParkingSpot] {
        let key = destinationKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return [] }
        return spots.filter { spot in
            guard spot.parkingRestriction != .prohibited, spot.isHidden != true else { return false }
            let fav = spot.buildingFavoriteKey?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let walk = spot.walkDestinationKey?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return fav == key || walk == key
        }
    }

    func rankedSpots(
        for destinationKey: String? = nil,
        candidates: [ParkingSpot],
        lockOverheads: [String: P3<TimeInterval>] = [:],
        weights: TripTradeOffWeights = TripTradeOffWeights()
    ) -> [ParkingSpot] {
        let normalizedKey = destinationKey?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let eligible = candidates.filter { spot in
            guard spot.parkingRestriction != .prohibited, spot.isHidden != true else { return false }
            guard let key = normalizedKey, !key.isEmpty else { return true }
            let keys = [spot.buildingFavoriteKey, spot.walkDestinationKey, spot.nearbyBuildingKey]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            return keys.isEmpty || keys.contains(key)
        }
        return eligible.sorted { lhs, rhs in
            let lScore = rankScore(
                for: lhs,
                walkSeconds: lhs.estimatedWalkDuration.value ?? Self.defaultWalkSeconds,
                lockSeconds: lockOverheads[lhs.id]?.value ?? Self.defaultLockSeconds,
                weights: weights
            )
            let rScore = rankScore(
                for: rhs,
                walkSeconds: rhs.estimatedWalkDuration.value ?? Self.defaultWalkSeconds,
                lockSeconds: lockOverheads[rhs.id]?.value ?? Self.defaultLockSeconds,
                weights: weights
            )
            return lScore < rScore
        }
    }

    func fasterRackAlert(
        currentSpot: ParkingSpot,
        candidates: [ParkingSpot],
        lockOverheads: [String: P3<TimeInterval>] = [:],
        destinationKey: String? = nil
    ) -> FasterRackAlert? {
        let currentTotal = (currentSpot.estimatedWalkDuration.value ?? Self.defaultWalkSeconds)
            + (lockOverheads[currentSpot.id]?.value ?? Self.defaultLockSeconds)
        let sorted = rankedSpots(for: destinationKey, candidates: candidates.filter { $0.id != currentSpot.id }, lockOverheads: lockOverheads)
        for best in sorted {
            guard best.estimatedWalkDuration.value != nil || lockOverheads[best.id]?.value != nil else { continue }
            let bestTotal = (best.estimatedWalkDuration.value ?? Self.defaultWalkSeconds)
                + (lockOverheads[best.id]?.value ?? Self.defaultLockSeconds)
            let saved = currentTotal - bestTotal
            if saved >= Self.fasterRackThresholdSeconds {
                let name = best.name ?? best.id
                return FasterRackAlert(
                    currentSpotID: currentSpot.id,
                    suggestedSpotID: best.id,
                    suggestedSpotName: name,
                    timeSavedSeconds: saved,
                    reason: "\(name) saves \(Int(saved.rounded()))s walk and lock time"
                )
            }
        }
        return nil
    }

    private func applyGatedEMA(observation x: Double, current: inout P3<Double>, variance: inout Double) -> Bool {
        let count: Int = { if case .estimated(_, let n) = current.provenance { return n }; return 0 }()
        guard count > 0, let prevMean = current.value else {
            current = .estimated(x, confidence: 1.0 / 6.0, sampleCount: 1)
            variance = 0.0
            return true
        }
        if count >= Self.minGatingSamples {
            let z = abs(x - prevMean) / max(sqrt(max(variance, 0)), 20)
            if z > Self.outlierSigmaLimit { return false }
        }
        let nextMean = (1.0 - Self.emaAlpha) * prevMean + Self.emaAlpha * x
        let nextVar = (1.0 - Self.emaAlpha) * variance + Self.emaAlpha * (x - prevMean) * (x - nextMean)
        let n = count + 1
        current = .estimated(nextMean, confidence: Double(n) / Double(n + 5), sampleCount: n)
        variance = max(0.0, nextVar)
        return true
    }
}
