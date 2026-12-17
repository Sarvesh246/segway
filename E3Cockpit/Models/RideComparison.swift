import Foundation

struct RideComparison: Identifiable {
    enum Metric: String, CaseIterable {
        case arrival = "ETA"
        case charge = "Arrival SoC"
        case efficiency = "Energy"

        var unit: String {
            switch self {
            case .arrival: "min"
            case .charge: "pp"
            case .efficiency: "Wh/mi"
            }
        }
    }

    let id: UUID
    let date: Date
    let predicted: TripMetrics
    let actual: TripMetrics
    let miles: ProvenancedValue<Double>?

    init(_ ride: TripRecord) {
        id = ride.id
        date = ride.rideStartedAt
        predicted = ride.predicted
        actual = ride.actual
        miles = ride.distanceMiles
    }

    func delta(_ metric: Metric) -> ProvenancedValue<Double> {
        switch metric {
        case .arrival:
            return compare(predicted.arrival, actual.arrival) { $1.timeIntervalSince($0) / 60 }
        case .charge:
            return compare(predicted.arrivalSoCPercent, actual.arrivalSoCPercent) { $1 - $0 }
        case .efficiency:
            guard let miles, case .measured = miles.provenance,
                  let distance = miles.value, distance.isFinite, distance > 0 else {
                return .unavailable(reason: "No measured ride distance")
            }
            return compare(predicted.energyWh, actual.energyWh) { ($1 - $0) / distance }
        }
    }

    private func compare<T: Sendable>(_ prediction: ProvenancedValue<T>, _ outcome: ProvenancedValue<T>,
                                      difference: (T, T) -> Double) -> ProvenancedValue<Double> {
        guard case .estimated = prediction.provenance, case .measured = outcome.provenance,
              let actual = outcome.value, let forecast = prediction.value,
              difference(forecast, actual).isFinite else {
            return .unavailable(reason: "Needs a prediction and measured outcome")
        }
        return prediction.map { difference($0, actual) }
    }

    static func weak(_ reading: ProvenancedValue<Double>) -> Bool {
        if case .estimated(let confidence, _) = reading.provenance { return confidence < 0.5 }
        return false
    }
}
