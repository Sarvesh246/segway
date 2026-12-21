import SwiftData
import SwiftUI

struct MaintenanceSheet: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    let odometerMiles: Double?
    var moving: Bool = false
    @Query(sort: \TripRecord.rideStartedAt, order: .reverse) private var records: [TripRecord]
    @AppStorage("controls.metric") private var metric = false
    @State private var log = MaintenanceTracker.load()
    @State private var psiInput: Double = 45
    @State private var statusMessage: String?
    @State private var logTick = 0

    private var factor: Double { metric ? 1.609344 : 1.0 }
    private var distanceUnit: String { metric ? "km" : "mi" }
    private var efficiencyUnit: String { metric ? "Wh/km" : "Wh/mi" }

    private var summary: MaintenanceSummary {
        MaintenanceTracker.summarize(odometerMiles: odometerMiles, records: records, log: log)
    }

    var body: some View {
        CardSheet(title: "Maintenance & Tires", moving: moving) {
            SheetCard("Service Schedule", icon: "wrench.and.screwdriver") {
                HStack {
                    Text("Tracked distance")
                        .foregroundStyle(P.textSecondary)
                    Spacer()
                    Text("\((summary.totalTrackedMiles * factor), format: .number.precision(.fractionLength(1))) \(distanceUnit)")
                        .font(F.reading)
                        .foregroundStyle(P.textPrimary)
                }

                Rectangle()
                    .fill(P.hairline.opacity(0.6))
                    .frame(height: M.hairlineWidth)

                VStack(spacing: S.md) {
                    ForEach(summary.items) { item in
                        serviceItemRow(item)
                    }
                }
            }

            if let delta = summary.efficiencyDelta {
                SheetCard("Tire Fill Efficiency Impact", icon: "bolt.fill") {
                    let saved = metric ? delta.savedWhPerMile / 1.609344 : delta.savedWhPerMile
                    let before = metric ? delta.beforeWhPerMile / 1.609344 : delta.beforeWhPerMile
                    let after = metric ? delta.afterWhPerMile / 1.609344 : delta.afterWhPerMile
                    let sign = saved >= 0 ? "+" : ""
                    Text("Efficiency changed by \(sign)\(saved, format: .number.precision(.fractionLength(1))) \(efficiencyUnit) since your last tire fill")
                        .font(F.detail.bold())
                        .foregroundStyle(delta.savedWhPerMile >= 0 ? P.regen : P.caution)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: S.md) {
                        statPill("Before", "\(before.formatted(.number.precision(.fractionLength(1)))) \(efficiencyUnit)")
                        statPill("After (\(delta.afterRideCount) rides)", "\(after.formatted(.number.precision(.fractionLength(1)))) \(efficiencyUnit)")
                    }
                }
            }

            SheetCard("Log Service", icon: "checkmark.seal") {
                Stepper(value: $psiInput, in: 30...60, step: 1) {
                    HStack {
                        Text("Target tire PSI")
                            .foregroundStyle(P.textPrimary)
                        Spacer()
                        Text("\(Int(psiInput)) PSI")
                            .font(F.reading)
                            .foregroundStyle(P.powerDrawAccent)
                    }
                }
                .padding(.vertical, S.xs)

                if let lastPSI = log.lastTirePSI, let lastDate = log.lastTirePumpAt {
                    Text("Last logged: \(Int(lastPSI.rounded())) PSI on \(lastDate.formatted(date: .abbreviated, time: .omitted))")
                        .drawerNote()
                }

                Button {
                    log = MaintenanceTracker.logTirePump(currentMiles: summary.totalTrackedMiles, psi: psiInput)
                    statusMessage = "Logged tire fill at \(Int(psiInput)) PSI."
                    logTick += 1
                } label: {
                    Label("Log Pumped Tires (\(Int(psiInput)) PSI)", systemImage: "gauge.with.dots.needle.67percent")
                        .font(F.detail.bold())
                        .frame(maxWidth: .infinity)
                        .gloveTapTarget()
                        .foregroundStyle(P.canvas)
                        .background(P.powerDraw, in: M.capsule)
                }

                Button {
                    log = MaintenanceTracker.logBrakeInspection(currentMiles: summary.totalTrackedMiles)
                    statusMessage = "Logged brake & stem-bolt inspection."
                    logTick += 1
                } label: {
                    Label("Log Brake & Stem-Bolt Check", systemImage: "wrench.and.screwdriver")
                        .font(F.detail)
                        .frame(maxWidth: .infinity)
                        .gloveTapTarget()
                        .foregroundStyle(P.textPrimary)
                        .background(P.surface2, in: M.capsule)
                        .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
                }

                if let statusMessage {
                    Label(statusMessage, systemImage: "checkmark.circle.fill")
                        .font(F.pill)
                        .foregroundStyle(P.regen)
                        .transition(.opacity)
                }
            }
        }
        .animation(DesignSystem.Motion.snappy, value: statusMessage)
        .cockpitHaptic(DesignSystem.Haptics.success, trigger: logTick)
    }

    private func serviceItemRow(_ item: MaintenanceItemStatus) -> some View {
        let ratio = min(1.0, max(0.0, item.milesSinceLast / max(1, item.milesLimit)))
        let accent = item.isDue ? P.caution : P.regen
        return VStack(alignment: .leading, spacing: S.xs) {
            HStack(spacing: S.sm) {
                Text(item.kind.rawValue)
                    .font(F.detail.bold())
                    .foregroundStyle(P.textPrimary)
                Spacer()
                Text(item.isDue ? "Due" : "OK")
                    .font(F.pill.bold())
                    .padding(.horizontal, S.sm)
                    .padding(.vertical, 3)
                    .background(accent.opacity(0.18), in: M.capsule)
                    .overlay(M.capsule.strokeBorder(accent.opacity(0.45), lineWidth: M.hairlineWidth))
                    .foregroundStyle(accent)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    M.capsule.fill(P.surface2)
                    M.capsule.fill(accent)
                        .frame(width: max(6, proxy.size.width * ratio))
                }
            }
            .frame(height: 6)
            Text(item.summary)
                .font(F.pill)
                .foregroundStyle(P.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func statPill(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(F.pill).foregroundStyle(P.textSecondary)
            Text(value).font(F.detail.bold()).foregroundStyle(P.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(S.sm)
        .background(P.canvas, in: RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous)
                .strokeBorder(P.hairline, lineWidth: M.hairlineWidth)
        )
    }
}
