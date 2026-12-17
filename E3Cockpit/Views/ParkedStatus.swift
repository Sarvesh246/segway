import PhotosUI
import SwiftUI

struct ParkedStatus: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    var data = ParkedSnapshot()
    var send: ((ParkedAction) -> Void)?
    var proximity: ProximityManager?
    var onAttachRackPhoto: ((Data) -> Void)?
    let connecting: Bool
    let connectionMessage: String?
    @State private var expanded = false
    @State private var selectedPhoto: PhotosPickerItem?
    @AppStorage("controls.metric") private var metric = false
    @Environment(\.dynamicTypeSize) private var size
    private var t: ScooterTelemetry { data.telemetry }
    private var soc: ProvenancedValue<Double> { t.stateOfChargePercent.displayed(connected: data.connected) }
    private var hasPairing: Bool { (try? KeychainCredentialStore.shared.loadBLEPairing()) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: S.sm) {
            if soc.value != nil || data.range.value != nil || t.batteryVoltage.value != nil {
                let stacked = size.isAccessibilitySize || soc.provenance.isStale
                let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                layout {
                    VStack(alignment: .leading, spacing: S.xs) {
                        Text(soc.value.map { $0.formatted(.number.precision(.fractionLength(0))) + "%" } ?? "—%")
                            .font(F.instrument)
                            .foregroundStyle(soc.provenance.isStale ? P.staleText : (soc.value == nil ? P.textSecondary : P.textPrimary))
                            .accessibilityLabel("Battery, \(soc.provenance.label)")
                            .accessibilityValue(soc.value.map { "\($0) percent" } ?? "Unavailable")
                        if let volts = t.batteryVoltage.displayed(connected: data.connected).value {
                            Text("\(volts, format: .number.precision(.fractionLength(1...2))) V")
                                .font(F.detail)
                                .foregroundStyle(data.connected ? P.textSecondary : P.staleText)
                        }
                    }
                    if !stacked { Spacer(minLength: S.xs) }
                    if data.range.value == nil, let miles = t.odometerMiles.displayed(connected: data.connected).value {
                        let value = metric ? miles * 1.609344 : miles
                        VStack(alignment: .trailing, spacing: S.xs) {
                            Text("Odometer").font(F.pill).foregroundStyle(P.textSecondary)
                            Text("\(value, format: .number.precision(.fractionLength(1))) \(metric ? "km" : "mi")")
                                .font(F.reading)
                                .foregroundStyle(data.connected ? P.textPrimary : P.staleText)
                        }
                    } else if data.range.value != nil {
                        Button { expanded.toggle() } label: {
                            VStack(alignment: .trailing, spacing: S.xs) {
                                Label("Est. Range", systemImage: expanded ? "chevron.up" : "chevron.down")
                                    .font(F.pill).foregroundStyle(P.textSecondary)
                                miles(data.range.map(\.realistic))
                            }.gloveTapTarget()
                        }.disabled(data.moving)
                    }
                }
                if expanded && !data.moving {
                    band("Optimistic", \.optimistic)
                    band("Realistic", \.realistic)
                    band("Conservative", \.conservative)
                }
                if let reserve = data.reserve.value {
                    Text("Reserve target · \(reserve.formatted())%")
                        .font(F.pill).foregroundStyle(reserveTint)
                        .padding(.horizontal, S.sm).padding(.vertical, S.xs)
                        .background(P.surface2, in: M.capsule)
                }
            } else if !data.connected && !hasPairing {
                VStack(alignment: .leading, spacing: S.xs) {
                    Text("Welcome to Segway +").font(F.reading)
                    Text("Pair your E3 Pro once to view live battery, change ride modes, and control lights automatically.")
                        .font(F.pill).foregroundStyle(P.textSecondary)
                }
            }
            connectionBar
            if let connectionMessage { Text(connectionMessage).font(F.pill).foregroundStyle(P.caution) }
            if !data.connected, data.parking != nil, onAttachRackPhoto != nil {
                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Label("Attach rack photo", systemImage: "camera")
                        .foregroundStyle(P.powerDrawAccent)
                }
                .gloveTapTarget()
                .onChange(of: selectedPhoto) { _, item in
                    guard let item else { return }
                    Task {
                        if let data = try? await item.loadTransferable(type: Data.self) {
                            onAttachRackPhoto?(data)
                        }
                        selectedPhoto = nil
                    }
                }
            }
        }.cockpitCard()
    }

    private var connectionBar: some View {
        let standby = data.connected && t.isScooterAwake.live == false
        return HStack(spacing: S.sm) {
            Circle()
                .fill(data.connected ? (standby ? P.caution : P.regen) : P.stale)
                .frame(width: S.sm, height: S.sm)
            Text(data.connected ? (standby ? "Standby · Off" : "Connected") : (connecting ? "Connecting…" : "Offline"))
                .font(F.detail)
                .lineLimit(1)
            if data.connected, let rssi = proximity?.filteredRSSI.live {
                Text("· \(rssi, format: .number.precision(.fractionLength(0))) dBm")
                    .font(F.pill)
                    .foregroundStyle(P.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: S.xs)
            if data.connected {
                if standby {
                    Button { send?(.wake) } label: {
                        Text("Turn On").font(F.detail).foregroundStyle(P.powerDrawAccent).gloveTapTarget()
                    }.disabled(data.moving || send == nil)
                } else {
                    Button { send?(.open(.settings)) } label: {
                        Image(systemName: "gearshape").foregroundStyle(P.textSecondary).gloveTapTarget()
                    }
                    .accessibilityLabel("Connection settings")
                    .disabled(data.moving || send == nil)
                }
            } else {
                Button { send?(.connectBLE) } label: {
                    Text(connecting ? "Connecting…" : (hasPairing ? "Connect" : "Pair Scooter"))
                        .font(F.detail)
                        .foregroundStyle(P.powerDrawAccent)
                        .lineLimit(1)
                        .gloveTapTarget()
                }.disabled(send == nil || connecting)
            }
        }
    }

    private var reserveTint: Color {
        guard let charge = soc.live, let floor = data.reserve.value else { return P.textSecondary }
        return charge <= floor ? P.critical : P.textPrimary
    }

    private func miles(_ reading: ProvenancedValue<Double>) -> some View {
        let converted = reading.map { metric ? $0 * 1.609344 : $0 }
        return TelemetryReadout(reading: converted) {
            Text("\($0, format: .number.precision(.fractionLength(1))) \(metric ? "km" : "mi")")
        }
    }

    private func band(_ title: String, _ key: KeyPath<ParkedSnapshot.Band, Double>) -> some View {
        HStack { Text(title); Spacer(); miles(data.range.map { $0[keyPath: key] }) }
    }
}
