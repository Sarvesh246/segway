import SwiftData
import SwiftUI

struct MaintenanceSheet: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    let odometerMiles: Double?
    @Query(sort: \TripRecord.rideStartedAt, order: .reverse) private var records: [TripRecord]
    @Environment(\.dismiss) private var dismiss
    @State private var log = MaintenanceTracker.load()
    @State private var psiInput: Double = 45

    private var summary: MaintenanceSummary {
        MaintenanceTracker.summarize(odometerMiles: odometerMiles, records: records, log: log)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Odometer & Service Schedule") {
                    HStack {
                        Text("Tracked Distance")
                            .font(F.detail)
                        Spacer()
                        Text("\(String(format: "%.1f", summary.totalTrackedMiles)) mi")
                            .font(F.detail)
                            .monospacedDigit()
                            .foregroundStyle(P.textPrimary)
                    }
                    ForEach(summary.items) { item in
                        VStack(alignment: .leading, spacing: S.xs) {
                            HStack {
                                Text(item.kind.rawValue)
                                    .font(F.detail)
                                Spacer()
                                Text(item.isDue ? "Due" : "OK")
                                    .font(F.pill)
                                    .padding(.horizontal, S.sm)
                                    .padding(.vertical, 3)
                                    .background((item.isDue ? P.caution : P.regen).opacity(0.18), in: M.capsule)
                                    .foregroundStyle(item.isDue ? P.caution : P.regen)
                            }
                            Text(item.summary)
                                .font(F.pill)
                                .monospacedDigit()
                                .foregroundStyle(P.textSecondary)
                        }
                        .padding(.vertical, 2)
                    }
                }

                if let delta = summary.efficiencyDelta {
                    Section("Tire Fill Efficiency Impact") {
                        VStack(alignment: .leading, spacing: S.xs) {
                            Text(delta.headline)
                                .font(F.detail)
                                .foregroundStyle(delta.savedWhPerMile >= 0 ? P.regen : P.caution)
                            Text("Before: \(String(format: "%.1f", delta.beforeWhPerMile)) Wh/mi → After (\(delta.afterRideCount) rides): \(String(format: "%.1f", delta.afterWhPerMile)) Wh/mi")
                                .font(F.pill)
                                .monospacedDigit()
                                .foregroundStyle(P.textSecondary)
                        }
                    }
                }

                Section("Log Service") {
                    Stepper(value: $psiInput, in: 30...60, step: 1) {
                        HStack {
                            Text("Target Tire PSI")
                            Spacer()
                            Text("\(Int(psiInput)) PSI")
                                .monospacedDigit()
                                .foregroundStyle(P.textSecondary)
                        }
                    }
                    Button {
                        log = MaintenanceTracker.logTirePump(currentMiles: summary.totalTrackedMiles, psi: psiInput)
                    } label: {
                        Label("Log Pumped Tires", systemImage: "gauge.with.dots.needle.67percent")
                    }

                    Button {
                        log = MaintenanceTracker.logBrakeInspection(currentMiles: summary.totalTrackedMiles)
                    } label: {
                        Label("Log Brake & Stem-Bolt Check", systemImage: "wrench.and.screwdriver")
                    }
                }
            }
            .navigationTitle("Maintenance & Tires")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
