import Foundation

struct BatteryLog {
    struct Sample: Identifiable, Codable {
        let id: Date
        let drop: ProvenancedValue<Double>
        let load: ProvenancedValue<Double>
        /// Samples separated by more than a minute belong to different chart lines.
        var run: Int = 0
    }

    private struct Saved: Codable {
        var samples: [Sample]
        var peaks: [ProvenancedValue<Double>]
    }

    func encoded() -> Data? { try? JSONEncoder().encode(Saved(samples: samples, peaks: peaks)) }

    mutating func restore(from data: Data) {
        guard samples.isEmpty, peaks.isEmpty, let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        samples = saved.samples
        peaks = saved.peaks
    }

    private(set) var samples: [Sample] = []
    private(set) var peaks: [ProvenancedValue<Double>] = []
    private var reference: (date: Date, volts: Double)?
    private var peak: ProvenancedValue<Double>?

    mutating func record(_ telemetry: ScooterTelemetry, connected: Bool, pluggedIn: Bool?,
                         watts: ProvenancedValue<Double>) {
        guard connected else {
            reference = nil
            peak = nil
            return
        }
        if pluggedIn == false, let peak {
            peaks = Array((peaks + [peak]).suffix(30))
            self.peak = nil
        }
        if pluggedIn == true {
            reference = nil
            let soc = telemetry.stateOfChargePercent
            if case .measured = soc.provenance, let percent = soc.value,
               percent > (peak?.value ?? -1) { peak = soc }
            return
        }
        let reading = telemetry.batteryVoltage
        guard case .measured(let time) = reading.provenance, let voltage = reading.value,
              case .measured(let powerTime) = watts.provenance, let power = watts.value,
              abs(time.timeIntervalSince(powerTime)) <= 1, voltage.isFinite, power.isFinite else { return }
        if abs(power) <= 1 {
            reference = (time, voltage)
        } else if power > 1, let reference,
                  (0...60).contains(time.timeIntervalSince(reference.date)),
                  samples.last.map({ time > $0.id }) ?? true {
            var run = samples.last?.run ?? 0
            if let previous = samples.last, time.timeIntervalSince(previous.id) > 60 { run += 1 }
            samples.append(Sample(id: time, drop: reading.map { reference.volts - $0 }, load: watts, run: run))
            if samples.count > 120 { samples.removeFirst() }
        }
    }

    static func deltas(_ cells: ProvenancedValue<[Double]>) -> ProvenancedValue<[Double]> {
        guard let values = cells.value, values.count > 1, values.allSatisfy(\.isFinite),
              let minimum = values.min() else { return .unavailable(reason: "No comparable groups") }
        return cells.map { $0.map { ($0 - minimum) * 1_000 } }
    }

    var habit: ProvenancedValue<String> {
        guard let last = peaks.last, case .measured(let date) = last.provenance else {
            return .unavailable(reason: "No observed charge sessions")
        }
        let high = peaks.filter { ($0.value ?? 0) > 80 }.count
        return .stale("\(high) of \(peaks.count) recent charges went above 80%.", lastMeasured: date)
    }
}
