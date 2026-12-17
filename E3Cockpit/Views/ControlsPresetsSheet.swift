import SwiftUI

struct ControlsPresetsSheet: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    @Environment(\.dynamicTypeSize) private var typeSize
    let ride: CockpitRide
    var applyDriveEffect: ((AmbientEffect) async -> AmbientWriteOutcome)? = nil
    var applyAmbientEffect: ((AmbientEffect, RideMode) async -> AmbientWriteOutcome)? = nil
    var applyAmbientEnabled: ((Bool) async -> ControlWriteOutcome)? = nil
    var applyRideMode: ((E3Gear) async -> ControlWriteOutcome)? = nil
    var applyTailLightMode: ((TailLightMode) async -> ControlWriteOutcome)? = nil
    var applyScooterSetting: ((UInt8, UInt16) async -> ControlWriteOutcome)? = nil
    var cooldownRemaining: (() async -> TimeInterval)? = nil

    @AppStorage("controls.startMPH") private var start = 2.0
    @AppStorage("controls.traction") private var traction = true
    @AppStorage("controls.recovery") private var recovery = "Medium"
    @AppStorage("controls.metric") private var metric = false
    @AppStorage("controls.proximity") private var proximity = false
    @AppStorage("controls.radius") private var radius = 1.0
    @State private var lastPreset = ""
    @State private var modeStatus: String?
    @State private var isUpdatingMode = false

    private var currentGear: E3Gear? {
        if ride.data.telemetry.walkMode?.live == true { return .walk }
        switch ride.data.telemetry.rideMode.live {
        case .eco: return .eco
        case .drive: return .drive
        case .sport: return .sport
        case nil: return nil
        }
    }

    var body: some View {
        DrawerLayout(title: "Controls & Lights", moving: ride.data.moving) {
            rideModeSection
            AmbientEffectsSection(
                ride: ride,
                applyDriveEffect: applyDriveEffect,
                applyAmbientEffect: applyAmbientEffect,
                applyAmbientEnabled: applyAmbientEnabled,
                applyTailLightMode: applyTailLightMode,
                cooldownRemaining: cooldownRemaining
            )
            presetsSection
            preferencesSection
            proximitySection
        }
        .cockpitHaptic(trigger: lastPreset)
        .task { ride.proximity.targetDistanceMeters = radius }
    }

    @ViewBuilder private var rideModeSection: some View {
        Section("Ride mode") {
            if ride.data.connected {
                let selection = Binding<E3Gear>(
                    get: { currentGear ?? .drive },
                    set: { newGear in updateMode(newGear) }
                )
                Picker("Ride mode", selection: selection) {
                    Text("Eco").tag(E3Gear.eco)
                    Text("Drive").tag(E3Gear.drive)
                    Text("Sport").tag(E3Gear.sport)
                    Text("Walk").tag(E3Gear.walk)
                }
                .pickerStyle(.segmented)
                .disabled(!ride.data.stopped || isUpdatingMode || applyRideMode == nil)
                if isUpdatingMode {
                    Label("Updating mode…", systemImage: "clock").drawerNote()
                } else if let modeStatus {
                    Text(modeStatus).drawerNote()
                } else if let label = ride.data.telemetry.modeLabel.live {
                    Text("Active: \(label)").drawerNote()
                }
            } else {
                Text("Connect your scooter while parked to switch between Eco, Drive, Sport, and Walk.").drawerNote()
            }
        }.drawerRows()
    }

    private var presetsSection: some View {
        Section("Quick presets") {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout())
                : AnyLayout(HStackLayout(spacing: S.md))
            layout {
                preset(.campus, symbol: "graduationcap")
                preset(.valet, symbol: "key")
            }.buttonStyle(.plain)
            if let presetStatus {
                Text(presetStatus).drawerNote()
            }
        }.drawerRows()
    }

    private var preferencesSection: some View {
        Section("Ride preferences") {
            VStack(alignment: .leading) {
                LabeledContent("Kick-start speed", value: speedLabel)
                Slider(value: $start, in: 1...5, step: 0.5) { Text("Kick-start speed") } onEditingChanged: { editing in
                    guard !editing, ride.data.stopped, let applyScooterSetting else { return }
                    let kmh = UInt16(max(1, min(10, Int((start * 1.609344).rounded()))))
                    Task { _ = await applyScooterSetting(0x7F, kmh) }
                }
                .accessibilityValue(speedLabel)
            }
            Toggle("Traction control (TCS)", isOn: $traction)
                .onChange(of: traction) { _, on in
                    guard ride.data.stopped, let applyScooterSetting else { return }
                    Task { _ = await applyScooterSetting(0xF3, on ? 1 : 0) }
                }
            Picker("Energy recovery", selection: $recovery) {
                ForEach(["Low", "Medium", "High"], id: \.self) { Text($0) }
            }
            .onChange(of: recovery) { _, level in
                guard ride.data.stopped, let applyScooterSetting else { return }
                let val: UInt16 = level == "Low" ? 0 : (level == "High" ? 2 : 1)
                Task { _ = await applyScooterSetting(0x76, val) }
            }
            Picker("Units", selection: $metric) {
                Text("Miles (mph)").tag(false)
                Text("Kilometers (km/h)").tag(true)
            }
        }.drawerRows()
    }

    private var proximitySection: some View {
        Section("Auto-unlock on approach") {
            Toggle("Unlock when nearby", isOn: $proximity)
            VStack(alignment: .leading) {
                LabeledContent("Range", value: distanceLabel)
                Slider(value: $radius, in: 0.5...5, step: 0.5) { Text("Target distance") }
                    .accessibilityValue(distanceLabel)
                    .onChange(of: radius) { _, newValue in
                        ride.proximity.targetDistanceMeters = newValue
                    }
            }.disabled(!proximity)
            if let rssi = ride.proximity.filteredRSSI.live {
                LabeledContent("Current signal") {
                    Text("\(rssi, format: .number.precision(.fractionLength(0))) dBm").telemetryFont()
                }
            }
            Text("Approximate distance based on Bluetooth signal strength.").drawerNote()
        }.drawerRows()
    }

    private func updateMode(_ gear: E3Gear) {
        guard let applyRideMode, ride.data.stopped, !isUpdatingMode else { return }
        isUpdatingMode = true
        modeStatus = nil
        Task {
            let outcome = await applyRideMode(gear)
            isUpdatingMode = false
            switch outcome {
            case .confirmed(let name, _), .sent(let name, _): modeStatus = "Switched to \(name)."
            case .readbackMismatch(let msg): modeStatus = msg
            case .blockedMovingOrStaleSpeed: modeStatus = "Park at 0 mph before changing mode."
            case .blockedDisconnected: modeStatus = "Connect scooter first."
            case .skippedDuplicate: break
            case .writeFailed: modeStatus = "Couldn't switch mode. Try again."
            }
        }
    }

    private var speedLabel: String { speedText(start) }

    private func speedText(_ mph: Double) -> String {
        (metric ? mph * 1.609344 : mph).formatted(.number.precision(.fractionLength(1)))
            + (metric ? " km/h" : " mph")
    }

    private var distanceLabel: String {
        (metric ? radius : radius / 0.3048).formatted(.number.precision(.fractionLength(1)))
            + (metric ? " m" : " ft")
    }

    private var presetStatus: String? {
        switch ride.automation.lastPresetOutcome {
        case .verified(let preset, _): "\(preset.rawValue) preset active."
        case .pendingHardwareVerification(let preset): "\(preset.rawValue) saved on this phone."
        case .blockedWhileMoving: "Park before switching presets."
        case .blockedDisconnected: "Saved on phone. Connect scooter to apply."
        case .readbackMismatch(let message): message
        case nil: nil
        }
    }

    private func preset(_ item: VehicleAutomationService.Preset, symbol: String) -> some View {
        let active = traction && start == item.startMPH && recovery == item.recoveryLevel && !proximity
        return Button {
            guard !ride.data.moving else { return }
            start = item.startMPH; traction = item.tractionControl
            recovery = item.recoveryLevel; proximity = item.proximityUnlock
            lastPreset = item.rawValue
            Task { await ride.automation.applyPreset(item, ride: ride) }
        } label: {
            VStack(spacing: S.xs) {
                Label(item.rawValue, systemImage: active ? "checkmark.circle.fill" : symbol)
                    .foregroundStyle(active ? P.regen : P.powerDraw)
                Text("\(speedText(item.startMPH)) · \(item.recoveryLevel)").drawerNote()
            }
            .frame(maxWidth: .infinity).gloveTapTarget()
            .padding(.vertical, S.sm)
            .background(P.surface2, in: RoundedRectangle(cornerRadius: DesignSystem.Metrics.controlRadius))
        }
    }
}

#Preview("Local presets") {
    ControlsPresetsSheet(ride: CockpitRide())
        .defaultAppStorage(UserDefaults(suiteName: "preview.controls") ?? .standard)
}
