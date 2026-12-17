import SwiftUI

struct ControlsPresetsSheet: View {
    private enum Glow: String, CaseIterable {
        case gauge = "Battery Gauge · parked"
        case night = "High-Visibility · night"
        case custom = "Custom Static"
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    let ride: CockpitRide
    @AppStorage("controls.startMPH") private var start = 2.0
    @AppStorage("controls.traction") private var traction = true
    @AppStorage("controls.recovery") private var recovery = "Medium"
    @AppStorage("controls.metric") private var metric = false
    @AppStorage("controls.glow") private var glow = Glow.gauge
    @AppStorage("controls.red") private var red = 128.0
    @AppStorage("controls.green") private var green = 128.0
    @AppStorage("controls.blue") private var blue = 128.0
    @AppStorage("controls.proximity") private var proximity = false
    @AppStorage("controls.radius") private var radius = 1.0
    @State private var lastPreset = ""

    var body: some View {
        DrawerLayout(title: "Controls & Presets", moving: ride.data.moving) {
            Section {
                let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(spacing: DesignSystem.Spacing.md))
                layout {
                    preset(.campus, symbol: "graduationcap")
                    preset(.valet, symbol: "key")
                }.buttonStyle(.plain)
                if let presetStatus {
                    Text(presetStatus).drawerNote()
                } else {
                    Text("Presets are saved on this phone. Scooter changes require verified Bluetooth support.")
                        .drawerNote()
                }
            } header: {
                Text("Local presets")
            }.drawerRows()

            Section("Ride preferences") {
                VStack(alignment: .leading) {
                    LabeledContent("Start speed", value: speedLabel)
                    Slider(value: $start, in: 1...5, step: 0.5) { Text("Start speed") }
                        .accessibilityValue(speedLabel)
                }
                Toggle("Traction control (TCS)", isOn: $traction)
                Picker("Energy recovery", selection: $recovery) {
                    ForEach(["Low", "Medium", "High"], id: \.self) { Text($0) }
                }
                Picker("Unit system", selection: $metric) {
                    Text("Imperial").tag(false)
                    Text("Metric").tag(true)
                }
            }.drawerRows()

            Section("Dynamic telemetry underglow") {
                Picker("Mode", selection: $glow) {
                    ForEach(Glow.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.inline)
                if glow == .custom {
                    HStack {
                        Circle().fill(DesignSystem.Palette.underglow(rgb))
                            .frame(width: DesignSystem.Metrics.minimumTouchTarget)
                            .accessibilityHidden(true)
                        VStack {
                            channel("R", $red)
                            channel("G", $green)
                            channel("B", $blue)
                        }
                    }
                }
                Button("Apply Underglow") {
                    guard let target = targetUnderglow, ride.data.stopped else { return }
                    Task { await ride.automation.syncDynamicUnderglow(target, ride: ride) }
                }
                .disabled(!ride.data.stopped || targetUnderglow == nil || ride.automation.isWritingRGB)
                if targetUnderglow == nil { Text("Battery gauge needs a live charge reading.").drawerNote() }
                if let underglowStatus {
                    Text(underglowStatus).drawerNote()
                }
                Text("To protect flash memory, color changes require at least 30 seconds between writes. Repeated colors are skipped.")
                    .drawerNote()
            }.drawerRows()

            Section("Smart RSSI proximity unlock") {
                Toggle("Unlock on approach", isOn: $proximity)
                VStack(alignment: .leading) {
                    LabeledContent("Target distance", value: distanceLabel)
                    Slider(value: $radius, in: 0.5...5, step: 0.5) { Text("Target distance") }
                        .accessibilityValue(distanceLabel)
                        .onChange(of: radius, initial: true) { _, newValue in
                            ride.proximity.targetDistanceMeters = newValue
                        }
                }.disabled(!proximity)
                LabeledContent("Filtered RSSI") {
                    TelemetryReadout(reading: ride.proximity.filteredRSSI) {
                        Text("\($0, format: .number.precision(.fractionLength(0))) dBm")
                    }
                }
                LabeledContent("Unlock threshold") {
                    Text("\(ride.proximity.unlockThresholdDBm, format: .number.precision(.fractionLength(0))) dBm")
                        .telemetryFont()
                }
                Text("Bluetooth signal strength varies with obstacles and phone position. Distance is approximate.")
                    .drawerNote()
            }.drawerRows()
        }
        .cockpitHaptic(trigger: lastPreset)
    }

    private var speedLabel: String {
        speedText(start)
    }

    private func speedText(_ mph: Double) -> String {
        (metric ? mph * 1.609344 : mph).formatted(.number.precision(.fractionLength(1)))
            + (metric ? " km/h" : " mph")
    }

    private var distanceLabel: String {
        (metric ? radius : radius / 0.3048).formatted(.number.precision(.fractionLength(1)))
            + (metric ? " m" : " ft")
    }

    private var rgb: RGBUnderglow {
        func component(_ value: Double) -> UInt8 { value.isFinite ? UInt8(min(255, max(0, value))) : 0 }
        return RGBUnderglow(red: component(red), green: component(green), blue: component(blue))
    }

    private var targetUnderglow: RGBUnderglow? {
        let mode: VehicleAutomationService.UnderglowMode = switch glow {
        case .gauge: .batteryGauge
        case .night: .highVisibility
        case .custom: .customStatic
        }
        return VehicleAutomationService.targetRGB(for: mode, telemetry: ride.data.telemetry, custom: rgb)
    }

    private var presetStatus: String? {
        switch ride.automation.lastPresetOutcome {
        case .verified(let preset, _): "\(preset.rawValue) preset verified via BLE readback."
        case .pendingHardwareVerification(let preset): "\(preset.rawValue) saved locally; BLE write pending Phase 0."
        case .blockedWhileMoving: "Preset changes require a confirmed stop."
        case .blockedDisconnected: "Saved locally. Connect scooter to write preset."
        case .readbackMismatch(let message): message
        case nil: nil
        }
    }

    private var underglowStatus: String? {
        switch ride.automation.lastUnderglowOutcome {
        case .written: "Underglow updated via BLE."
        case .skippedUnchanged: "Skipped: color matches last written value."
        case .skippedCooldown(let remaining): "Cooldown active: \(Int(ceil(remaining)))s remaining."
        case .blockedWhileMoving: "Underglow changes require a confirmed stop."
        case .blockedDisconnected: "Connect scooter to write underglow."
        case .pendingHardwareVerification: "Underglow BLE write pending Phase 0 verification."
        case nil: nil
        }
    }

    private func channel(_ name: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(name)
            Slider(value: value, in: 0...255, step: 1) { Text(name) }
            Text(value.wrappedValue.formatted(.number.precision(.fractionLength(0)))).drawerNote()
        }
    }

    private func preset(_ item: VehicleAutomationService.Preset, symbol: String) -> some View {
        let active = traction && start == item.startMPH && recovery == item.recoveryLevel && !proximity
        return Button {
            guard !ride.data.moving else { return }
            start = item.startMPH
            traction = item.tractionControl
            recovery = item.recoveryLevel
            proximity = item.proximityUnlock
            lastPreset = item.rawValue
            Task { await ride.automation.applyPreset(item, ride: ride) }
        } label: {
            VStack(spacing: DesignSystem.Spacing.xs) {
                Label(item.rawValue, systemImage: active ? "checkmark.circle.fill" : symbol)
                    .foregroundStyle(active ? DesignSystem.Palette.regen : DesignSystem.Palette.powerDraw)
                Text("\(speedText(item.startMPH)) · \(item.recoveryLevel)").drawerNote()
                Text("TCS on · RSSI off").drawerNote()
            }
            .frame(maxWidth: .infinity).gloveTapTarget()
            .padding(.vertical, DesignSystem.Spacing.sm)
            .background(DesignSystem.Palette.surface2,
                        in: RoundedRectangle(cornerRadius: DesignSystem.Metrics.controlRadius))
        }
    }
}

#Preview("Local presets") {
    ControlsPresetsSheet(ride: CockpitRide())
        .defaultAppStorage(UserDefaults(suiteName: "preview.controls") ?? .standard)
}
