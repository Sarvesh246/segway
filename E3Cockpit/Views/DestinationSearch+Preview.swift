import SwiftData
import SwiftUI

extension DestinationSearch {
    @ViewBuilder var preview: some View {
        Toggle("Include the ride back", isOn: $includeReturn)
        if !stages.isEmpty, let origin {
            RoutePreviewMap(origin: origin, stages: stages)
                .frame(height: DesignSystem.Dashboard.scooterHeight)
                .clipShape(RoundedRectangle(cornerRadius: DesignSystem.Metrics.cardRadius))
            let miles = TripEngine.estimate(stages.reduce(0) { $0 + $1.ride.miles })
            let minutes = TripEngine.estimate(stages.reduce(0) { $0 + $1.ride.seconds } / 60)
            let solution = previewSolution(origin: origin, stages: stages)
            let arrival = solution.card.plan.visits.last?.remainingSoCPercent ?? .unavailable(reason: "Battery unavailable")
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: S.sm)) : AnyLayout(HStackLayout())
            layout {
                TelemetryReadout(reading: miles) {
                    Text("\(metric ? $0 * 1.609344 : $0, format: .number.precision(.fractionLength(1))) \(metric ? "km" : "mi")")
                }
                Spacer()
                TelemetryReadout(reading: minutes) { Text("\(Int(ceil($0))) min") }
                Spacer()
                TelemetryReadout(reading: arrival) { Text("\(Int($0.rounded()))% arrival") }
            }
            HStack {
                Text(includeReturn ? "Round trip" : "One-way")
                if let reserve = ride.data.reserve.value {
                    Text("· Reserve \(reserve, format: .number.precision(.fractionLength(0)))%")
                }
            }.font(F.pill).foregroundStyle(P.textSecondary)
            if solution.card.feasibility.status == .infeasible && !ride.data.telemetry.stateOfChargePercent.displayed(connected: ride.data.connected).provenance.isStale {
                Text("This route would use your battery reserve. Charge first or choose a closer destination.")
                    .font(F.pill).foregroundStyle(P.caution)
            } else {
                Text(arrival.value == nil ? "Battery status unknown · Phone-only navigation ready. Check scooter access."
                    : "Cycling directions · Check scooter access. Times exclude stops.")
                    .font(F.pill).foregroundStyle(P.textSecondary)
            }
            Button {
                guard ride.showPosition else {
                    message = "Location lost. Wait for GPS, then try again."
                    return
                }
                guard !ride.data.moving, let start = ride.planning.startCycling else { return }
                message = start(origin, stages)
                if message == nil { dismiss() }
            } label: {
                Label("Start ride", systemImage: "location.fill").frame(maxWidth: .infinity).gloveTapTarget()
                    .foregroundStyle(P.canvas).background(P.regen, in: Capsule())
            }.disabled(ride.data.moving || !ride.showPosition || ride.planning.startCycling == nil || ride.guidanceID != nil)
            if !ride.showPosition { Text("Waiting for a current GPS location…").drawerNote() }
            if ride.guidanceID != nil { Text("End the current route in Cockpit first.").drawerNote() }
        }
    }

    func previewBattery() -> TripEngine.Battery {
        let profile = profiles.first ?? IntelligenceProfile()
        let data = ride.data
        let reserve = data.reserve.value != nil ? data.reserve
            : EnergyPredictor.resolvedReservePercent(profile: profile, recentRecords: records)
        return TripEngine.Battery(
            charge: data.telemetry.stateOfChargePercent.displayed(connected: data.connected),
            mode: data.telemetry.rideMode.displayed(connected: data.connected),
            capacity: EnergyPredictor.resolvedCapacityWh(learned: profile.usableCapacityWh),
            rates: profile.energyBaselines,
            reserve: reserve,
            conditions: conditions
        )
    }

    private func previewSolution(origin: GeoCoordinate, stages: [TripEngine.Stage]) -> TripEngine.Solution {
        TripEngine.solve(
            title: stages.first?.stop.title ?? "Ride",
            origin: origin, stages: stages, battery: previewBattery(), now: .now, startNow: true
        )
    }
}
