import GoogleMaps
import SwiftUI

extension GoogleMapBridgeView {
    static func validatedObsidianStyle() -> GMSMapStyle? {
        guard let url = Bundle.main.url(forResource: "google_maps_obsidian", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              (try? JSONSerialization.jsonObject(with: data)) != nil else {
            return nil
        }
        return try? GMSMapStyle(contentsOfFileURL: url)
    }

    static func gradeColor(_ grade: ProvenancedValue<Double>) -> Color {
        if grade.provenance.isStale { return DesignSystem.Palette.stale }
        guard let value = grade.value else { return DesignSystem.Palette.powerDrawAccent }
        if value > 12 { return DesignSystem.Palette.caution }
        return value < 0 ? DesignSystem.Palette.regen : DesignSystem.Palette.powerDrawAccent
    }

    func draw(_ envelope: ReachabilityEnvelope, on map: GMSMapView) -> [GMSOverlay] {
        typealias P = DesignSystem.Palette
        typealias D = DesignSystem.Dashboard
        guard let points = envelope.boundary.value, points.count >= 3,
              let first = points.first, let ring = path(points) else { return [] }
        if points.last != first { ring.add(first.location) }
        let area = GMSPolygon(path: ring)
        area.fillColor = UIColor(D.reachFill)
        area.strokeWidth = 0
        area.map = map

        let edge = GMSPolyline(path: ring)
        let source = envelope.boundary.provenance
        let color = UIColor(source.isStale ? P.stale : P.powerDrawAccent)
        edge.strokeWidth = 1.5
        edge.strokeColor = color
        edge.zIndex = 1
        if envelope.dashed {
            edge.spans = GMSStyleSpans(
                ring, [.solidColor(color), .solidColor(UIColor(D.transparent))],
                D.dashMeters, GMSLengthKind.rhumb
            )
        }
        edge.map = map
        return [area, edge]
    }

    func path(_ points: [GeoCoordinate]) -> GMSMutablePath? {
        guard points.count >= 2, points.allSatisfy(\.isValid) else { return nil }
        let path = GMSMutablePath()
        for point in points { path.add(point.location) }
        return path
    }

    func overlayPill(_ text: String, icon: String, tint: Color, in host: UIView) -> UIView {
        let badge = UIHostingConfiguration {
            Label(text, systemImage: icon)
                .font(DesignSystem.Typography.pill).foregroundStyle(tint)
                .padding(DesignSystem.Spacing.sm)
                .background(DesignSystem.Palette.surface1, in: DesignSystem.Metrics.capsule)
        }.margins(.all, 0).makeContentView()
        badge.isUserInteractionEnabled = false
        badge.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.topAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor, constant: DesignSystem.Spacing.sm),
            badge.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: DesignSystem.Spacing.sm),
            badge.trailingAnchor.constraint(lessThanOrEqualTo: host.trailingAnchor, constant: -DesignSystem.Spacing.sm)
        ])
        return badge
    }
}

extension GeoCoordinate {
    var location: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}
