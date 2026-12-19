import Charts
import SwiftData
import SwiftUI

struct BatteryHealthView: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    let ride: CockpitRide
    @AppStorage("charge.guard") private var guardEnabled = false
    @Query private var profiles: [IntelligenceProfile]
    private var data: ParkedSnapshot { ride.data }
    private var log: BatteryLog { ride.batteryLog }

    var body: some View {
        CardSheet(title: "Battery & Charging", moving: data.moving) {
            if data.connected && data.telemetry.isScooterAwake.live == false {
                SheetCard("Standby", icon: "powersleep") {
                    Text("Turn on your scooter to see its battery level and cell health.").drawerNote()
                    Button { ride.send?(.wake) } label: {
                        Text("Turn on scooter").frame(maxWidth: .infinity).gloveTapTarget()
                            .foregroundStyle(P.canvas).background(P.regen, in: DesignSystem.Metrics.capsule)
                    }
                }
            } else if data.connected || data.telemetry.batteryVoltage.value != nil || data.telemetry.chargeCycles.value != nil {
                SheetCard("Pack", icon: "battery.75percent") {
                    LabeledContent("Battery level") {
                        TelemetryReadout(reading: data.telemetry.stateOfChargePercent.displayed(connected: data.connected)) {
                            Text("\($0, specifier: "%.0f")%")
                        }
                    }
                    LabeledContent("Voltage") {
                        TelemetryReadout(reading: data.telemetry.batteryVoltage.displayed(connected: data.connected)) {
                            Text("\($0, specifier: "%.2f") V")
                        }
                    }
                    LabeledContent("Charge cycles") {
                        TelemetryReadout(reading: data.telemetry.chargeCycles.displayed(connected: data.connected)) {
                            Text($0.formatted())
                        }
                    }
                    let temperature = data.telemetry.batteryTemperatureCelsius.displayed(connected: data.connected)
                    if temperature.value != nil {
                        LabeledContent("Battery temp") {
                            TelemetryReadout(reading: temperature) { Text("\($0, specifier: "%.0f") °C") }
                        }
                    }
                    let controller = data.telemetry.controllerTemperatureCelsius.displayed(connected: data.connected)
                    if controller.value != nil {
                        LabeledContent("Controller temp") {
                            TelemetryReadout(reading: controller) { Text("\($0, specifier: "%.0f") °C") }
                        }
                    }
                }
            } else {
                SheetCard("Pack", icon: "battery.75percent") {
                    ObsidianEmptyState(
                        icon: "battery.75percent",
                        title: "No live battery reading",
                        subtitle: "Connect while awake for voltage, cycles, and cell balance."
                    )
                }
            }
            let standby = data.connected && data.telemetry.isScooterAwake.live == false
            if !log.samples.isEmpty || (data.connected && !standby) {
                SheetCard("Voltage sag under load", icon: "waveform.path.ecg") { sag }
            }
            if !standby, data.telemetry.cellGroupVoltages.value?.isEmpty == false {
                SheetCard("Cell balance", icon: "square.grid.3x3") { groups }
            }
            SheetCard("Battery health & habits", icon: "heart") {
                capacity
                if let habit = log.habit.value {
                    Text(habit).drawerNote()
                }
            }
            SheetCard("Charging status", icon: "bolt") {
                if data.activeCharge == nil {
                    Text("Charging hasn’t been confirmed. Alerts and smart plug actions are paused.").drawerNote()
                }
                if data.activeCharge != nil || ride.chargingGuard.eta80Daily.value != nil || ride.chargingGuard.eta100Trip.value != nil {
                    LabeledContent("80% Daily ETA") {
                        TelemetryReadout(reading: ride.chargingGuard.eta80Daily) {
                            Text($0.formatted(date: .omitted, time: .shortened))
                        }
                    }
                    LabeledContent("100% Trip ETA") {
                        TelemetryReadout(reading: ride.chargingGuard.eta100Trip) {
                            Text($0.formatted(date: .omitted, time: .shortened))
                        }
                    }
                }
                LabeledContent("Always-On Screen") {
                    Text(ride.chargingGuard.isAlwaysOnActive ? "Active" : "Standby")
                        .foregroundStyle(ride.chargingGuard.isAlwaysOnActive ? P.regen : P.textSecondary)
                }
                LabeledContent("80% alert") {
                    Text(ride.chargingGuard.notificationSentThisSession ? "Sent this session" : (guardEnabled ? "Waiting" : "Off"))
                        .foregroundStyle(P.textSecondary)
                }
            }
            ChargingSettings(ride: ride)
        }
    }

    @ViewBuilder private var sag: some View {
        if let last = log.samples.last {
            VStack(alignment: .leading, spacing: DesignSystem.Spacing.md) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let fresh = data.connected && context.date.timeIntervalSince(last.id) < 3
                    TelemetryReadout(reading: last.drop.displayed(connected: fresh)) {
                        Text("\($0, specifier: "%.2f") V")
                    }
                    TelemetryReadout(reading: last.load.displayed(connected: fresh), font: F.pill) {
                        Text("Load · \($0, specifier: "%.0f") W")
                    }
                }
                Chart(log.samples) { point in
                    if let volts = point.drop.value {
                        LineMark(x: .value("Time", point.id), y: .value("Drop (V)", volts),
                                 series: .value("Run", point.run))
                            .foregroundStyle(data.connected ? P.powerDrawAccent : P.stale)
                        if point.id == last.id {
                            PointMark(x: .value("Time", point.id), y: .value("Drop (V)", volts))
                                .foregroundStyle(P.powerDraw)
                        }
                    }
                }.drawerPlot()
                .accessibilityLabel("Voltage drop over time, in volts")
                Text("Drop from the latest idle voltage within 60 seconds.").drawerNote()
            }
        } else {
            ObsidianEmptyState(
                icon: "waveform.path.ecg",
                title: "No sag samples yet",
                subtitle: "Voltage drop plots appear after riding or pulling load."
            )
        }
    }

    private var groups: some View {
        let cells = data.telemetry.cellGroupVoltages.displayed(connected: data.connected)
        let deltas = BatteryLog.deltas(cells)
        return VStack(alignment: .leading, spacing: DesignSystem.Spacing.md) {
            TelemetryReadout(reading: deltas.map { $0.max() ?? 0 }) {
                Text("\($0, specifier: "%.1f") mV spread")
            }
            if let values = deltas.value {
                Chart(values.indices, id: \.self) { index in
                    BarMark(x: .value("Group", String(index + 1)),
                            y: .value("Delta (mV)", values[index]))
                        .foregroundStyle(deltas.provenance.isStale ? P.stale : P.powerDrawAccent)
                }.drawerPlot()
                .accessibilityLabel("Cell imbalance in millivolts, by group")
                Text("Millivolts above the lowest group, in BMS order.").drawerNote()
            }
        }
    }

    @ViewBuilder private var capacity: some View {
        let profile = profiles.first
        let estimate = profile?.usableCapacityWh ?? .unavailable(reason: "No model")
        let history = (profile?.capacityHistory ?? []).filter { $0.usableWh.value != nil }.sorted { $0.recordedAt < $1.recordedAt }
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.md) {
            if estimate.value != nil {
                TelemetryReadout(reading: estimate) { Text("\($0, specifier: "%.1f") Wh usable") }
            }
            if case .estimated(let confidence, let count) = estimate.provenance {
                Text("\(confidence.formatted(.percent.precision(.fractionLength(0)))) confidence · \(count) samples")
                    .drawerNote().padding(DesignSystem.Spacing.sm)
                    .background(P.surface2, in: DesignSystem.Metrics.capsule)
            }
            if let last = history.last {
                Text("Usable Wh over time").drawerNote().provenancePill(for: last.usableWh)
                Chart(history) { observation in
                    if let wh = observation.usableWh.value {
                        LineMark(x: .value("Date", observation.recordedAt), y: .value("Wh", wh))
                            .symbol(.circle).foregroundStyle(P.regen)
                    }
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .drawerPlot()
            } else {
                ObsidianEmptyState(
                    icon: "chart.line.uptrend.xyaxis",
                    title: "Building capacity history",
                    subtitle: "Usable Wh trends appear after a few rides and charges."
                )
            }
        }
    }
}

#Preview("Battery offline") {
    BatteryHealthView(ride: CockpitRide())
        .modelContainer(for: IntelligenceProfile.self, inMemory: true)
}
