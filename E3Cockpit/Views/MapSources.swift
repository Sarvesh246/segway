import SwiftUI

struct MapSources: View {
    let camera: DataProvenance
    let segments: [GoogleMapBridgeView.Segment]

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.sm) {
            Text("GPS · \(camera.hudLabel)").foregroundStyle(camera.tint)
            if GoogleMapBridgeView.configured && !segments.isEmpty {
                let labels = Set(segments.map { $0.gradePercent.provenance.hudLabel })
                Text("Grade · " + labels.sorted().joined(separator: " / "))
            }
        }
        .font(DesignSystem.Typography.pill)
        .padding(DesignSystem.Spacing.xs)
        .background(DesignSystem.Palette.surface1, in: DesignSystem.Metrics.capsule)
        .allowsHitTesting(false)
    }
}
