import Foundation

/// One directed segment's physical and calibrated inputs, shared by local and routed estimates.
struct SegmentCostKernel {
    let miles, riseMeters, massKg, speedMPH, headwindMPH, baselineWhPerMile: Double
    let learnedMultiplier, seasonalFactor, recoveryFraction: Double
    let stops: Int

    var wattHours: Double {
        let airspeed = max(0, (speedMPH + headwindMPH) / speedMPH)
        // Preserve the calibrated wind prior near calm and the quadratic drag response.
        let wind = min(1.60, max(0.70, 1 + 0.0125 * speedMPH * (airspeed * airspeed - 1)))
        let flat = miles * baselineWhPerMile * learnedMultiplier * wind * (1 + 0.05 * Double(stops))
        let gravityWh = massKg * 9.80665 / 3_600
        let climb = gravityWh * max(0, riseMeters) / 0.78
        let regen = recoveryFraction * gravityWh * max(0, -riseMeters)
        // A cold pack accepts less regenerative charge as well as delivering less.
        return max(0, (flat + climb) * seasonalFactor - regen / max(1, seasonalFactor))
    }
}
