import SwiftUI

struct ControlsPresetsSheet: View {
    private enum Glow: String, CaseIterable {
        case gauge = "Battery Gauge · parked"
        case night = "High-Visibility · night"
        case custom = "Custom Static"
    }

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
                HStack(spacing: DesignSystem.Spacing.md) {
                    preset("Campus", symbol: "graduationcap", speed: 2, level: "Medium")
                    preset("Valet", symbol: "key", speed: 3, level: "Low")
                }.buttonStyle(.plain)
                Text("Saved on this iPhone only. Scooter settings and unlock are inactive until device support is verified.")
                    .drawerNote()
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
                Text("To protect flash memory, color changes require at least 30 seconds between writes. Repeated colors are skipped.")
                    .drawerNote()
            }.drawerRows()

            Section("Smart RSSI proximity unlock") {
                Toggle("Unlock on approach", isOn: $proximity)
                VStack(alignment: .leading) {
                    LabeledContent("Target distance", value: distanceLabel)
                    Slider(value: $radius, in: 0.5...5, step: 0.5) { Text("Target distance") }
                        .accessibilityValue(distanceLabel)
                }.disabled(!proximity)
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
        RGBUnderglow(red: UInt8(red), green: UInt8(green), blue: UInt8(blue))
    }

    private func channel(_ name: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(name)
            Slider(value: value, in: 0...255, step: 1) { Text(name) }
            Text(Int(value.wrappedValue).formatted()).drawerNote()
        }
    }

    private func preset(_ name: String, symbol: String, speed: Double, level: String) -> some View {
        let active = traction && start == speed && recovery == level && !proximity
        return Button {
            guard !ride.data.moving else { return }
            start = speed
            traction = true
            recovery = level
            proximity = false
            lastPreset = name
        } label: {
            VStack(spacing: DesignSystem.Spacing.xs) {
                Label(name, systemImage: active ? "checkmark.circle.fill" : symbol)
                    .foregroundStyle(active ? DesignSystem.Palette.regen : DesignSystem.Palette.powerDraw)
                Text("\(speedText(speed)) · \(level)").drawerNote()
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
