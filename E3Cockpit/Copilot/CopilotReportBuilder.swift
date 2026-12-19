import Foundation

/// Turns live or last-known readings into the full scooter report. Missing values stay missing.
@MainActor
enum CopilotReportBuilder {
    static func build(ride: CockpitRide, settings: ScooterControllerSettings?, metric: Bool,
                      now: Date = .now) -> CopilotScooterReport {
        let t = ride.data.telemetry
        let connected = ride.data.connected
        func number(_ value: ProvenancedValue<Double>, _ digits: Int, _ unit: String,
                    scale: Double = 1) -> ProvenancedValue<String> {
            value.displayed(connected: connected).map {
                ($0 * scale).formatted(.number.precision(.fractionLength(0...digits))) + unit
            }
        }
        func text<T: Sendable>(_ value: ProvenancedValue<T>,
                               _ format: (T) -> String) -> ProvenancedValue<String> {
            value.displayed(connected: connected).map(format)
        }
        func row(_ label: String, _ icon: String, _ value: ProvenancedValue<String>) -> CopilotReading {
            .init(label: label, icon: icon, value: value)
        }
        let onOff = { (on: Bool) in on ? "On" : "Off" }
        let distanceScale = metric ? 1.609344 : 1
        let cells = t.cellGroupVoltages.displayed(connected: connected).value ?? []

        var battery = [
            row("Voltage", "bolt", number(t.batteryVoltage, 2, " V")),
            row("Current", "arrow.left.arrow.right", number(t.batteryCurrentAmps, 2, " A")),
            row("Power", "gauge.with.needle", number(t.powerWatts, 0, " W")),
            row("Temperature", "thermometer.medium", number(t.batteryTemperatureCelsius, 0, " °C")),
            row("Charge cycles", "arrow.triangle.2.circlepath", text(t.chargeCycles) { $0.formatted() })
        ]
        if let low = cells.min(), let high = cells.max() {
            let spread = Int(((high - low) * 1000).rounded())
            battery.append(row("Cell spread", "square.grid.3x3",
                               t.cellGroupVoltages.displayed(connected: connected).map { _ in "\(spread) mV" }))
        }
        let drive = [
            row("Speed", "speedometer",
                number(t.speedMPH, 1, metric ? " km/h" : " mph", scale: distanceScale)),
            row("Ride mode", "dial.medium", t.modeLabel.displayed(connected: connected)),
            row("Lock", "lock", text(t.isLocked) { $0 ? "Locked" : "Unlocked" }),
            row("Guard mode", "shield", text(t.guardModeEnabled, onOff)),
            row("Controller temp", "cpu", number(t.controllerTemperatureCelsius, 0, " °C"))
        ]
        var lights = [
            row("Deck lights", "sparkles", text(t.ambient.enabled, onOff)),
            row("Headlight", "headlight.high.beam", text(t.isHeadlightOn, onOff)),
            row("Tail light", "light.beacon.max", text(t.tailLightMode) { $0.label })
        ]
        for mode in RideMode.allCases {
            lights.append(row("\(mode.rawValue.capitalized) effect", "paintpalette",
                              text(t.ambient.effect(for: mode)) { $0.label }))
        }
        func setting(_ value: String?) -> ProvenancedValue<String> {
            value.map { .measured($0, at: now) } ?? .unavailable(reason: "Not read")
        }
        let scooter = [
            row("Odometer", "road.lanes",
                number(t.odometerMiles, 1, metric ? " km" : " mi", scale: distanceScale)),
            row("Kick-start", "figure.walk.motion",
                setting(settings?.kickStartMPH.map { "\($0.formatted()) mph" })),
            row("Traction control", "car.side", setting(settings?.tractionControl.map(onOff))),
            row("Energy recovery", "leaf", setting(settings?.recoveryLevel))
        ]

        var chips = [connected ? "Connected" : "Offline"]
        if connected, let awake = t.isScooterAwake.live { chips.append(awake ? "On" : "Standby") }
        if let locked = t.isLocked.displayed(connected: connected).value {
            chips.append(locked ? "Locked" : "Unlocked")
        }
        if let mode = t.modeLabel.displayed(connected: connected).value { chips.append(mode) }
        if ride.data.activeCharge != nil { chips.append("Charging") }

        return CopilotScooterReport(
            battery: t.stateOfChargePercent.displayed(connected: connected),
            range: ride.data.range.map { $0.realistic * distanceScale },
            rangeUnit: metric ? "km" : "mi",
            chips: chips,
            sections: [
                .init(title: "Battery", icon: "battery.75percent", rows: battery),
                .init(title: "Ride", icon: "speedometer", rows: drive),
                .init(title: "Lights", icon: "lightbulb", rows: lights),
                .init(title: "Scooter", icon: "scooter", rows: scooter)
            ],
            cellVolts: cells
        )
    }
}
