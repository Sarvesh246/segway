import SwiftUI
import UIKit

struct MapSources: View {
    let camera: DataProvenance
    let segments: [GoogleMapBridgeView.Segment]
    var locationDenied = false

    private var gpsTitle: String {
        if locationDenied { return "Location Off · Settings" }
        switch camera {
        case .measured: return "GPS · Live"
        case .stale: return "GPS · Last known"
        case .estimated: return "GPS · Estimated"
        case .unavailable: return "GPS · Locating…"
        }
    }

    private var gpsTint: Color {
        locationDenied ? DesignSystem.Palette.caution : camera.tint
    }

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.sm) {
            if locationDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                Button {
                    UIApplication.shared.open(url)
                } label: {
                    Label(gpsTitle, systemImage: "location.slash")
                        .foregroundStyle(gpsTint)
                        .gloveTapTarget()
                }
            } else {
                Text(gpsTitle).foregroundStyle(gpsTint)
            }
            if segments.contains(where: { $0.gradePercent.value != nil }) {
                let labels = Set(segments.map { $0.gradePercent.provenance.hudLabel })
                Text("Grade · " + labels.sorted().joined(separator: " / "))
            }
        }
        .font(DesignSystem.Typography.pill)
        .padding(.horizontal, DesignSystem.Spacing.md)
        .padding(.vertical, DesignSystem.Spacing.xs)
        .background(DesignSystem.Palette.surface1, in: DesignSystem.Metrics.capsule)
        .allowsHitTesting(locationDenied)
    }
}

struct RangeReachabilityBanner: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    let ride: CockpitRide
    let bands: TripMapSnapshot.Bands?

    var body: some View {
        Group {
            if let bands, ride.data.connected, ride.data.telemetry.stateOfChargePercent.live != nil {
                HStack(alignment: .top, spacing: S.sm) {
                    key("Conservative", bands.conservative)
                    key("Realistic", bands.realistic)
                    key("Optimistic", bands.optimistic)
                }
            } else {
                HStack(spacing: S.sm) {
                    if !ride.data.connected {
                        Text("Connect scooter to see battery range")
                        if let send = ride.send {
                            Spacer(minLength: S.xs)
                            Button("Connect") { send(.connectBLE) }.foregroundStyle(P.powerDrawAccent)
                        }
                    } else if ride.data.telemetry.isScooterAwake.live == false {
                        Text("Scooter is off — turn it on to see range")
                        if let send = ride.send {
                            Spacer(minLength: S.xs)
                            Button("Turn On") { send(.wake) }.foregroundStyle(P.regen)
                        }
                    } else if ride.data.telemetry.stateOfChargePercent.live == nil {
                        Text("Reading battery level…")
                    } else {
                        Text("Calculating range rings…")
                    }
                }
            }
        }
        .font(DesignSystem.Typography.pill)
        .padding(S.sm)
        .background(P.surface1, in: RoundedRectangle(cornerRadius: DesignSystem.Metrics.controlRadius))
    }

    private func key(_ name: String, _ band: ReachabilityEnvelope) -> some View {
        VStack(spacing: S.xs) {
            Text(name)
            Rectangle().frame(height: DesignSystem.Dashboard.edgeWidth)
                .foregroundStyle(band.boundary.provenance.isStale ? P.stale : P.powerDrawAccent)
                .mask {
                    if band.dashed {
                        HStack(spacing: S.xs) {
                            ForEach(0..<6, id: \.self) { _ in Rectangle() }
                        }
                    } else { Rectangle() }
                }
            ProvenancePill(source: band.boundary.provenance)
        }.frame(maxWidth: .infinity)
    }
}
