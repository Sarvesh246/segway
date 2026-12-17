import Foundation

struct MetricAccuracy: Equatable, Sendable {
    let mae: Double
    let rmse: Double
    let bias: Double
    let sampleCount: Int
    let weakPredictionCount: Int

    var hasWeakPredictions: Bool { weakPredictionCount > 0 }

    init(mae: Double, rmse: Double, bias: Double, sampleCount: Int, weakPredictionCount: Int = 0) {
        self.mae = mae
        self.rmse = rmse
        self.bias = bias
        self.sampleCount = sampleCount
        self.weakPredictionCount = weakPredictionCount
    }
}

struct AccuracySummary: Equatable, Sendable {
    let etaMinutes: P3<MetricAccuracy>
    let arrivalSoCPP: P3<MetricAccuracy>
    let energyWhPerMile: P3<MetricAccuracy>

    var hasWeakPredictions: Bool {
        (etaMinutes.value?.hasWeakPredictions ?? false)
            || (arrivalSoCPP.value?.hasWeakPredictions ?? false)
            || (energyWhPerMile.value?.hasWeakPredictions ?? false)
    }
}

struct ModelAccuracyTracker: Sendable {
    static let windowSize = 30

    func summarize(_ records: [TripRecord]) -> AccuracySummary {
        let recent = records
            .sorted { $0.rideStartedAt > $1.rideStartedAt }
            .prefix(Self.windowSize)
            .map(RideComparison.init)
        return summarize(Array(recent))
    }

    func summarize(_ comparisons: [RideComparison]) -> AccuracySummary {
        let recent = Array(comparisons.sorted { $0.date > $1.date }.prefix(Self.windowSize))
        return AccuracySummary(
            etaMinutes: summarizeMetric(.arrival, in: recent),
            arrivalSoCPP: summarizeMetric(.charge, in: recent),
            energyWhPerMile: summarizeMetric(.efficiency, in: recent)
        )
    }

    func weakPredictionFlags(in records: [TripRecord]) -> [RideComparison.Metric: Int] {
        let recent = records
            .sorted { $0.rideStartedAt > $1.rideStartedAt }
            .prefix(Self.windowSize)
            .map(RideComparison.init)
        var counts: [RideComparison.Metric: Int] = [:]
        for metric in RideComparison.Metric.allCases {
            let weakCount = recent.filter { RideComparison.weak($0.delta(metric)) }.count
            if weakCount > 0 { counts[metric] = weakCount }
        }
        return counts
    }

    private func summarizeMetric(_ metric: RideComparison.Metric, in comparisons: [RideComparison]) -> P3<MetricAccuracy> {
        var errors: [Double] = []
        var weakCount = 0
        for comparison in comparisons {
            let delta = comparison.delta(metric)
            guard let value = delta.value, value.isFinite else { continue }
            errors.append(value)
            if RideComparison.weak(delta) { weakCount += 1 }
        }
        let n = errors.count
        guard n > 0 else {
            return .unavailable(reason: "No completed \(metric.rawValue) comparisons")
        }
        let mae = errors.reduce(0.0) { $0 + abs($1) } / Double(n)
        let rmse = sqrt(errors.reduce(0.0) { $0 + $1 * $1 } / Double(n))
        let bias = errors.reduce(0.0, +) / Double(n)
        let confidence = min(1.0, Double(n) / 15.0)
        return .estimated(
            MetricAccuracy(mae: mae, rmse: rmse, bias: bias, sampleCount: n, weakPredictionCount: weakCount),
            confidence: confidence,
            sampleCount: n
        )
    }
}
