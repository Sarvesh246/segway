import Foundation

struct CommuteROISummary: Equatable, Sendable {
    let rideCount: Int
    let totalMiles: Double
    let totalKWh: Double
    let chargingCostUSD: Double
    let timeSavedMinutesVsWalk: Double
    let estimatedSavingsVsUberUSD: Double
    let costPerFullChargeUSD: Double
    let electricityRatePerKWh: Double
}

/// Computes cumulative commuter ROI from completed TripRecords:
/// time saved vs. walking, kWh consumed, real wall-charging cost, and savings vs. rideshare.
enum CommuteROILedger {
    static let defaultElectricityRatePerKWh = 0.15 // ~$0.05 per 340 Wh full charge
    static let chargerEfficiency = 0.88
    static let packCapacityKWh = 0.340
    static let walkingSpeedMPH = 3.0
    static let defaultScooterSpeedMPH = 12.5
    static let uberBaseFareUSD = 4.50
    static let uberPerMileUSD = 1.65

    static func summarize(
        records: [TripRecord],
        electricityRatePerKWh: Double = defaultElectricityRatePerKWh
    ) -> CommuteROISummary {
        let rate = max(0.05, electricityRatePerKWh)
        var miles = 0.0
        var whTotal = 0.0
        var savedMinutes = 0.0
        var uberAvoided = 0.0
        var count = 0

        for record in records {
            let d = max(0, record.distanceMiles?.value ?? 0)
            guard d >= 0.05 else { continue }
            count += 1
            miles += d

            let wh = record.actual.energyWh.value ?? (d * 18.0)
            whTotal += max(0, wh)

            let walkMinutes = (d / walkingSpeedMPH) * 60.0
            let rideMinutes: Double = {
                if let arrival = record.actual.arrival.value, arrival > record.rideStartedAt {
                    let elapsed = arrival.timeIntervalSince(record.rideStartedAt) / 60.0
                    if elapsed > 0.5 && elapsed < 180 { return elapsed }
                }
                return (d / defaultScooterSpeedMPH) * 60.0
            }()
            savedMinutes += max(0, walkMinutes - rideMinutes)
            uberAvoided += uberBaseFareUSD + d * uberPerMileUSD
        }

        let kWhFromWall = (whTotal / 1000.0) / chargerEfficiency
        let chargeCost = kWhFromWall * rate
        let fullChargeCost = (packCapacityKWh / chargerEfficiency) * rate

        return CommuteROISummary(
            rideCount: count,
            totalMiles: miles,
            totalKWh: kWhFromWall,
            chargingCostUSD: chargeCost,
            timeSavedMinutesVsWalk: savedMinutes,
            estimatedSavingsVsUberUSD: max(0, uberAvoided - chargeCost),
            costPerFullChargeUSD: fullChargeCost,
            electricityRatePerKWh: rate
        )
    }
}
