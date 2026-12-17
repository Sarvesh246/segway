import Foundation

struct DecisionAndReserveModel: Sendable {
    static let stepEta = 0.05
    static let minWeight = 0.05
    static let maxWeight = 0.70
    static let baseFloorPercent = 10.0
    static let defaultMaxReservePercent = 30.0
    static let defaultUncertaintyGain = 1.5

    func updateTradeOffWeights(
        chosen: TripTradeOffWeights,
        alternatives: [TripTradeOffWeights],
        current: inout TripTradeOffWeights
    ) {
        let chosenVec = normalizedVector(chosen)
        let altMean: [Double]
        if alternatives.isEmpty {
            altMean = [0.25, 0.25, 0.25, 0.25]
        } else {
            let vectors = alternatives.map(normalizedVector)
            let count = Double(vectors.count)
            altMean = (0..<4).map { idx in vectors.reduce(0.0) { $0 + $1[idx] } / count }
        }

        // Identify the dominant preference dimension in the accepted proposal relative to rejected ones.
        let deltas = (0..<4).map { chosenVec[$0] - altMean[$0] }
        let dominantIndex = deltas.enumerated().max(by: { $0.element < $1.element })?.offset
            ?? chosenVec.enumerated().max(by: { $0.element < $1.element })?.offset
            ?? 0

        var updated = normalizedVector(current)
        for i in 0..<4 {
            if i == dominantIndex {
                updated[i] += Self.stepEta
            } else {
                updated[i] -= Self.stepEta / 3.0
            }
            updated[i] = min(max(updated[i], Self.minWeight), Self.maxWeight)
        }

        let sum = updated.reduce(0, +)
        let norm = sum > 0 ? updated.map { $0 / sum } : [0.25, 0.25, 0.25, 0.25]
        current = TripTradeOffWeights(
            travelTime: norm[0],
            energy: norm[1],
            walking: norm[2],
            preferredSegments: norm[3]
        )
    }

    func adaptiveReservePercent(
        params: AdaptiveReserveParameters,
        socRMSEPercentPoints: P3<Double>,
        defaultFloorPercent: Double = baseFloorPercent,
        unfamiliarDeltaPercent: Double = 0.0,
        coldDeltaPercent: Double = 0.0
    ) -> P3<Double> {
        let userMin = max(0.0, params.minimumSoCPercent ?? defaultFloorPercent)
        let userMax = max(userMin, params.maximumSoCPercent ?? Self.defaultMaxReservePercent)

        if params.isEnabled == false {
            return .estimated(min(max(defaultFloorPercent, userMin), userMax), confidence: 0, sampleCount: 0)
        }

        guard let sigmaRoute = socRMSEPercentPoints.value, sigmaRoute.isFinite, sigmaRoute >= 0 else {
            let fallback = min(max(max(userMin, Self.baseFloorPercent + max(0, unfamiliarDeltaPercent) + max(0, coldDeltaPercent)), userMin), userMax)
            return .estimated(fallback, confidence: 0, sampleCount: 0)
        }

        let k = max(0.0, params.uncertaintyWeight ?? Self.defaultUncertaintyGain)
        let unfamiliar = max(0.0, unfamiliarDeltaPercent.isFinite ? unfamiliarDeltaPercent : 0.0)
        let cold = max(0.0, coldDeltaPercent.isFinite ? coldDeltaPercent : 0.0)

        // Reserve_adaptive = max(Reserve_userMin, 10% + k * sigma_route + delta_unfamiliar + delta_cold)
        let raw = max(userMin, Self.baseFloorPercent + k * sigmaRoute + unfamiliar + cold)
        let clamped = min(max(raw, userMin), userMax)

        let (conf, count): (Double, Int) = switch socRMSEPercentPoints.provenance {
        case .estimated(let c, let n): (c, n)
        case .measured: (1.0, 1)
        default: (0.0, 0)
        }
        return .estimated(clamped, confidence: conf, sampleCount: count)
    }

    func coldDeltaPercent(fahrenheit: Double) -> Double {
        guard fahrenheit.isFinite else { return 0 }
        return min(8.0, 0.08 * max(0.0, 55.0 - fahrenheit))
    }

    func unfamiliarDeltaPercent(unfamiliarFraction: Double) -> Double {
        guard unfamiliarFraction.isFinite else { return 0 }
        return 5.0 * min(max(unfamiliarFraction, 0.0), 1.0)
    }

    private func normalizedVector(_ weights: TripTradeOffWeights) -> [Double] {
        let raw = [
            max(0.0, weights.travelTime ?? 0.25),
            max(0.0, weights.energy ?? 0.25),
            max(0.0, weights.walking ?? 0.25),
            max(0.0, weights.preferredSegments ?? 0.25)
        ]
        let sum = raw.reduce(0, +)
        return sum > 0 ? raw.map { $0 / sum } : [0.25, 0.25, 0.25, 0.25]
    }
}
