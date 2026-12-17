import SwiftUI

struct ScooterMapOptionCard: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics

    let option: TripMapSnapshot.Option
    let moving: Bool
    let canStart: Bool
    let onDismiss: () -> Void
    let onAdd: () -> Void
    let onStart: () -> Void

    var body: some View {
        let trip = option.candidate
        VStack(alignment: .leading, spacing: S.sm) {
            HStack {
                Text(trip.stop.title).font(F.reading)
                Spacer()
                Button(action: onDismiss) {
                    Image(systemName: "xmark").gloveTapTarget()
                }.accessibilityLabel("Dismiss destination")
            }
            TelemetryReadout(reading: trip.addedDuration, font: F.detail) {
                Text("\(signed($0 / 60)) min")
            }
            TelemetryReadout(reading: trip.addedEnergyWh, font: F.detail) {
                Text("\(signed($0)) Wh")
            }
            TelemetryReadout(reading: option.batterySavingsPercent, font: F.detail) {
                Text("\($0 >= 0 ? "Saves" : "Uses") \(abs($0).formatted())% battery")
            }
            TelemetryReadout(reading: option.durationBandMinutes, font: F.detail) { band in
                Text("Trip · \(band.lowerBound.formatted())–\(band.upperBound.formatted()) min")
            }
            if case .estimated(let confidence, _) = option.durationBandMinutes.provenance {
                Text("\(confidence.formatted(.percent)) confidence").font(F.pill).foregroundStyle(P.textSecondary)
            }
            if !option.isRack && trip.feasibility.status == .feasible {
                Button(action: onAdd) {
                    Label("Add to itinerary", systemImage: "plus.circle.fill")
                        .frame(maxWidth: .infinity).gloveTapTarget()
                        .foregroundStyle(P.textPrimary).background(P.surface2, in: M.capsule)
                }.disabled(moving)
            }
            Button(action: onStart) {
                Label("Start route", systemImage: "location.fill")
                    .frame(maxWidth: .infinity).gloveTapTarget()
                    .foregroundStyle(P.canvas).background(P.powerDraw, in: M.capsule)
            }.disabled(!canStart || trip.feasibility.status != .feasible)
        }.cockpitCard()
    }

    private func signed(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)).sign(strategy: .always()))
    }
}
