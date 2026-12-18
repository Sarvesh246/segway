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
