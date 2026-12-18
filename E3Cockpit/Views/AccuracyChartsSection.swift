import Charts
import SwiftUI

struct AccuracyChartsSection: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    let rides: [RideComparison]

    var body: some View {
        if rides.prefix(30).contains(where: { ride in
            RideComparison.Metric.allCases.contains { ride.delta($0).value != nil }
        }) {
            trends
        } else {
            Section("Model accuracy trends") {
                ObsidianEmptyState(
                    icon: "chart.xyaxis.line",
                    title: "No accuracy trends yet",
                    subtitle: "Complete a routed ride to compare predictions with actuals."
                )
            }.drawerRows()
        }
    }

    private var trends: some View {
        Section {
            ForEach(RideComparison.Metric.allCases, id: \.self) { metric in
                if rides.prefix(30).contains(where: { $0.delta(metric).value != nil }) { trend(metric) }
            }
        } header: {
            Text("Model accuracy trends")
        } footer: {
            Text("How far off each prediction was over the last 30 rides. Lower is better. Amber diamonds mark low-confidence predictions.")
                .drawerNote()
        }.drawerRows()
    }

    private func trend(_ metric: RideComparison.Metric) -> some View {
        let points = rides.prefix(30).reversed().filter { $0.delta(metric).value != nil }
        let latest = points.last?.delta(metric) ?? .unavailable(reason: "No comparisons")
        let weak = points.filter { RideComparison.weak($0.delta(metric)) }.count
        return VStack(alignment: .leading, spacing: DesignSystem.Spacing.sm) {
            Text("\(metric.rawValue) error · \(metric.unit)").drawerNote()
            TelemetryReadout(reading: latest) { Text("\(abs($0), specifier: "%.1f") \(metric.unit)") }
            if weak > 0 {
                Text("\(weak) weak predictions").font(F.pill).foregroundStyle(P.caution)
                    .padding(DesignSystem.Spacing.sm)
                    .background(P.surface2, in: DesignSystem.Metrics.capsule)
            }
            if !points.isEmpty {
                Chart(points) { point in
                    let delta = point.delta(metric)
                    if let value = delta.value {
                        LineMark(x: .value("Ride", point.date), y: .value(metric.unit, abs(value)))
                            .foregroundStyle(P.powerDrawAccent)
                        PointMark(x: .value("Ride", point.date), y: .value(metric.unit, abs(value)))
                            .symbol(RideComparison.weak(delta) ? BasicChartSymbolShape.diamond : .circle)
                            .foregroundStyle(RideComparison.weak(delta) ? P.caution : P.powerDraw)
                    }
                }.drawerPlot(height: DesignSystem.Dashboard.mapHeight)
            }
        }.padding(.vertical, DesignSystem.Spacing.sm)
    }
}

struct RideHistoryRow: View {
    let ride: RideComparison
    @AppStorage("controls.metric") private var metricUnits = false

    var body: some View {
        DisclosureGroup {
            if let miles = ride.miles {
                TelemetryReadout(reading: miles, font: DesignSystem.Typography.detail) {
                    Text("\(metricUnits ? $0 * 1.609344 : $0, format: .number.precision(.fractionLength(2))) \(metricUnits ? "km" : "mi")")
                }
            }
            pair("Arrival", ride.predicted.arrival, ride.actual.arrival) {
                $0.formatted(date: .omitted, time: .shortened)
            }
            pair("Charge", ride.predicted.arrivalSoCPercent, ride.actual.arrivalSoCPercent) {
                $0.formatted(.number.precision(.fractionLength(1))) + "%"
            }
            pair("Energy used", ride.predicted.energyWh, ride.actual.energyWh) {
                $0.formatted(.number.precision(.fractionLength(1))) + " Wh"
            }
            Text("Actual minus predicted").drawerNote()
            ForEach(RideComparison.Metric.allCases, id: \.self) { metric in
                let delta = ride.delta(metric)
                VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                    Text(metric.rawValue).drawerNote()
                    TelemetryReadout(reading: delta, font: DesignSystem.Typography.detail) {
                        Text("\($0, specifier: "%+.1f") \(metric.unit)")
                    }
                    if RideComparison.weak(delta) {
                        Text("Weak prediction").drawerNote()
                    }
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                Text(ride.date.formatted(date: .abbreviated, time: .shortened))
                Text(preview).drawerNote()
            }
        }
    }

    private var preview: String {
        var parts: [String] = []
        if let miles = ride.miles?.value {
            let value = metricUnits ? miles * 1.609344 : miles
            parts.append(value.formatted(.number.precision(.fractionLength(1))) + (metricUnits ? " km" : " mi"))
        }
        if let arrival = ride.actual.arrival.value {
            let minutes = max(1, Int((arrival.timeIntervalSince(ride.date) / 60).rounded()))
            parts.append("\(minutes) min")
        }
        return parts.isEmpty ? "No distance recorded" : parts.joined(separator: " · ")
    }

    private func pair<T: Sendable>(_ title: String, _ prediction: ProvenancedValue<T>,
                                   _ actual: ProvenancedValue<T>, format: (T) -> String) -> some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            Text(title).drawerNote()
            LabeledContent("Predicted", value: prediction.value.map(format) ?? "—")
            Text(prediction.provenance.label).drawerNote()
            LabeledContent("Actual", value: actual.value.map(format) ?? "—")
            if case .measured(let date) = actual.provenance {
                Text("Measured · " + date.formatted(date: .abbreviated, time: .shortened)).drawerNote()
            } else {
                Text(actual.provenance.label).drawerNote()
            }
        }
    }
}
