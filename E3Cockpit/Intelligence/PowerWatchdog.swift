import Foundation

struct PowerStressAssessment: Equatable, Sendable {
    enum Level: String, Equatable, Sendable {
        case nominal = "Nominal"
        case elevated = "Elevated"
        case critical = "Cutback Risk"
    }

    let level: Level
    let voltageSagVolts: Double?
    let batteryTempC: Double?
    let controllerTempC: Double?
    let summary: String
    let recommendation: String?
}

/// Evaluates live voltage sag, cold-pack chemistry, and BMS/ESC thermal margins
/// before power cutback occurs on steep grades or cold mornings.
enum PowerWatchdog {
    static let nominalFullVoltage = 41.5
    static let nominalEmptyVoltage = 31.5

    static func evaluate(
        telemetry: ScooterTelemetry,
        restingVoltage: Double? = nil,
        upcomingGradePercent: Double? = nil
    ) -> PowerStressAssessment? {
        let liveVoltage = telemetry.batteryVoltage.live
        let liveSoC = telemetry.stateOfChargePercent.live
        let bmsTemp = telemetry.batteryTemperatureCelsius.live
        let escTemp = telemetry.controllerTemperatureCelsius.live
        let watts = telemetry.powerWatts.live ?? 0

        guard liveVoltage != nil || bmsTemp != nil || escTemp != nil else { return nil }

        let baselineV: Double? = {
            if let restingVoltage, restingVoltage > 28 { return restingVoltage }
            guard let soc = liveSoC else { return nil }
            let frac = min(1.0, max(0.0, soc / 100.0))
            return nominalEmptyVoltage + (nominalFullVoltage - nominalEmptyVoltage) * frac
        }()

        let sagV: Double? = {
            guard let liveVoltage, let baselineV else { return nil }
            return max(0, baselineV - liveVoltage)
        }()

        let isColdPack = (bmsTemp ?? 20) <= 10.0
        let isVeryColdPack = (bmsTemp ?? 20) <= 4.0
        let isWarmESC = (escTemp ?? 25) >= 60.0
        let isHotESC = (escTemp ?? 25) >= 72.0
        let isHotBMS = (bmsTemp ?? 25) >= 48.0
        let steepAhead = (upcomingGradePercent ?? 0) >= 6.0

        let highSag = (sagV ?? 0) >= 2.8 || (liveVoltage ?? 40) <= 33.2
        let moderateSag = (sagV ?? 0) >= 1.7 || (liveVoltage ?? 40) <= 34.5

        if isHotESC || isHotBMS || (highSag && (isColdPack || steepAhead || watts >= 450)) {
            let reason: String
            if isHotESC {
                reason = "ESC thermal limit near (\(Int((escTemp ?? 0).rounded()))°C)"
            } else if isHotBMS {
                reason = "Battery warm (\(Int((bmsTemp ?? 0).rounded()))°C)"
            } else {
                reason = "Heavy sag (\(String(format: "%.1f", sagV ?? 0))V)"
            }
            return PowerStressAssessment(
                level: .critical,
                voltageSagVolts: sagV,
                batteryTempC: bmsTemp,
                controllerTempC: escTemp,
                summary: reason,
                recommendation: "Ease throttle or switch to Drive mode to avoid cutback."
            )
        }

        if isVeryColdPack || isWarmESC || moderateSag || (isColdPack && steepAhead) {
            let reason: String
            if isColdPack {
                reason = "Cold pack (\(Int((bmsTemp ?? 0).rounded()))°C) · sag \(String(format: "%.1f", sagV ?? 0))V"
            } else if isWarmESC {
                reason = "ESC warming (\(Int((escTemp ?? 0).rounded()))°C)"
            } else {
                reason = "Voltage sag \(String(format: "%.1f", sagV ?? 0))V under load"
            }
            return PowerStressAssessment(
                level: .elevated,
                voltageSagVolts: sagV,
                batteryTempC: bmsTemp,
                controllerTempC: escTemp,
                summary: reason,
                recommendation: steepAhead ? "Steep grade ahead — smooth throttle prevents cutback." : nil
            )
        }

        return PowerStressAssessment(
            level: .nominal,
            voltageSagVolts: sagV,
            batteryTempC: bmsTemp,
            controllerTempC: escTemp,
            summary: "Pack & ESC nominal",
            recommendation: nil
        )
    }
}
