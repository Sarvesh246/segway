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
    @Environment(\.dynamicTypeSize) private var size
    private var t: ScooterTelemetry { data.telemetry }
    private var soc: ProvenancedValue<Double> { t.stateOfChargePercent.displayed(connected: data.connected) }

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
                        TelemetryReadout(reading: t.batteryVoltage.displayed(connected: data.connected), font: F.detail) {
                            Text("\($0, format: .number.precision(.fractionLength(1...3))) V")
                        }
                    }
                    if !stacked { Spacer(minLength: S.xs) }
                    if data.range.value == nil, t.odometerMiles.value != nil {
                        VStack(alignment: .trailing, spacing: S.xs) {
                            Text("Odometer").font(F.pill).foregroundStyle(P.textSecondary)
                            TelemetryReadout(reading: t.odometerMiles.displayed(connected: data.connected), font: F.reading) {
                                Text("\($0, format: .number.precision(.fractionLength(1))) mi")
                            }
                        }
                    } else {
                    Button { expanded.toggle() } label: {
                        VStack(alignment: .trailing, spacing: S.xs) {
                            Label("Realistic", systemImage: expanded ? "chevron.up" : "chevron.down")
                                .font(F.pill).foregroundStyle(P.textSecondary)
                            miles(data.range.map(\.realistic))
                        }.gloveTapTarget()
                    }.disabled(data.moving || data.range.value == nil)
                    }
                }
                if expanded && !data.moving {
                    band("Optimistic", \.optimistic)
                    band("Realistic", \.realistic)
                    band("Conservative", \.conservative)
                }
                if data.reserve.value != nil {
                    TelemetryReadout(reading: data.reserve, font: F.pill, tint: reserveTint) {
                        Text("Adaptive reserve · \($0.formatted())%")
                    }
                    .padding(S.sm).background(P.surface2, in: M.capsule)
                }
            }
            HStack(spacing: S.sm) {
                Circle().fill(data.connected ? P.regen : P.stale).frame(width: S.sm, height: S.sm)
                Text(data.connected ? "Bluetooth linked" : "Disconnected").font(F.detail)
                if let rssi = proximity?.filteredRSSI, rssi.value != nil {
                    TelemetryReadout(reading: rssi, font: F.pill) {
                        Text("\($0, format: .number.precision(.fractionLength(0))) dBm")
                    }
                }
                Spacer()
                if data.connected {
                    Button { send?(.release) } label: {
                        Text("Release to Segway App").foregroundStyle(P.powerDrawAccent).gloveTapTarget()
                    }.disabled(data.moving || send == nil)
                } else {
                    Button { send?(.connectBLE) } label: {
                        Text(connecting ? "Connecting…" : "Connect").foregroundStyle(P.powerDrawAccent).gloveTapTarget()
                    }.disabled(send == nil || connecting)
                }
            }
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

    private var reserveTint: Color {
        guard let charge = soc.live, let floor = data.reserve.value else { return P.textSecondary }
        return charge <= floor ? P.critical : P.textPrimary
    }

    private func miles(_ reading: ProvenancedValue<Double>) -> some View {
        TelemetryReadout(reading: reading) { Text("\($0, format: .number.precision(.fractionLength(1))) mi") }
    }

    private func band(_ title: String, _ key: KeyPath<ParkedSnapshot.Band, Double>) -> some View {
        HStack { Text(title); Spacer(); miles(data.range.map { $0[keyPath: key] }) }
    }
}
