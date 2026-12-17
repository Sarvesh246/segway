import SwiftUI
import GoogleMaps

@MainActor
struct GoogleMapBridgeView: UIViewRepresentable {
    private typealias P = DesignSystem.Palette
    private typealias D = DesignSystem.Dashboard
    private typealias S = DesignSystem.Spacing

    struct Camera: Equatable {
        var target: GeoCoordinate
        var bearing: Double = 0
        var zoom: Float = 17
        var tilt: Double = 50
    }

    struct Segment: Equatable {
        var points: [GeoCoordinate]
        var gradePercent: ProvenancedValue<Double>
    }

    struct Rack: Equatable {
        var title: String
        var coordinate: GeoCoordinate
        var optionID: UUID?
        var isRack = true
    }

    enum RouteKind {
        case standard, betaBicycle, betaWalking
    }

    struct Layers: Equatable {
        var segments: [Segment] = []
        var routeKind: RouteKind = .standard
        /// Supply outermost first. Overlapping translucent interiors indicate nesting.
        var envelopes: [ReachabilityEnvelope] = []
        var racks: [Rack] = []
    }

    var camera: Camera
    var tracking = true
    var layers = Layers()
    var interactive = true
    var riding = false
    var recenter = 0
    var bottomInset: CGFloat = 0
    var showPosition = false
    var fitPins = false
    var onSelect: ((UUID) -> Void)?

    static var configured: Bool {
        MapsState.shared.ensureSDKActivated { GMSServices.provideAPIKey($0) }
    }

    @MainActor final class Coordinator: NSObject, @preconcurrency GMSMapViewDelegate {
        var select: ((UUID) -> Void)?

        func mapView(_ mapView: GMSMapView, didTap marker: GMSMarker) -> Bool {
            guard let id = marker.userData as? UUID, let select else { return false }
            select(id)
            return true
        }

        func mapView(_ mapView: GMSMapView, willMove gesture: Bool) {
            if gesture { userPanned = true }
        }

        var map: GMSMapView?
        var badge: UIView?
        var rider: GMSMarker?
        var camera: Camera?
        var recenter = 0
        var userPanned = false
        var layers: Layers?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.backgroundColor = UIColor(P.canvas)
        guard Self.configured else {
            let message = UIHostingConfiguration {
                Label("Google Maps key required", systemImage: "map")
                    .font(DesignSystem.Typography.detail).foregroundStyle(P.textSecondary)
            }.makeContentView()
            pin(message, inside: host)
            return host
        }
        let map = GMSMapView(options: GMSMapViewOptions())
        if let url = Bundle.main.url(forResource: "google_maps_obsidian", withExtension: "json") {
            map.mapStyle = try? GMSMapStyle(contentsOfFileURL: url)
        }
        map.isBuildingsEnabled = true
        map.delegate = context.coordinator
        pin(map, inside: host)
        context.coordinator.map = map
        return host
    }

    private func pin(_ view: UIView, inside host: UIView) {
        host.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            view.topAnchor.constraint(equalTo: host.topAnchor),
            view.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
    }

    func updateUIView(_ host: UIView, context: Context) {
        let state = context.coordinator
        guard let map = state.map else { return }
        state.select = interactive && !riding ? onSelect : nil
        map.settings.setAllGesturesEnabled(interactive)
        map.settings.compassButton = interactive && !riding
        if map.padding.bottom != bottomInset {
            map.padding = UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
        }
        let recentered = state.recenter != recenter
        if recentered { state.userPanned = false }
        if camera.target.isValid, state.camera == nil || recentered || (tracking && !state.userPanned && state.camera != camera) {
            state.recenter = recenter
            let position = GMSCameraPosition(
                target: camera.target.location, zoom: camera.zoom,
                bearing: camera.bearing, viewingAngle: camera.tilt
            )
            if state.camera == nil { map.camera = position }
            else { map.animate(to: position) }
            state.camera = camera
        }
        // Reattach after map.clear() without rebuilding route geometry on each GPS fix.
        defer {
            if showPosition && camera.target.isValid {
                if state.rider == nil {
                    let marker = GMSMarker(position: camera.target.location)
                    marker.icon = UIImage(systemName: "location.north.circle.fill")?
                        .withTintColor(UIColor(P.powerDrawAccent), renderingMode: .alwaysOriginal)
                    marker.groundAnchor = CGPoint(x: 0.5, y: 0.5)
                    marker.isTappable = false
                    marker.zIndex = 3
                    state.rider = marker
                }
                state.rider?.position = camera.target.location
                state.rider?.map = map
            } else {
                state.rider?.map = nil
            }
        }
        guard state.layers != layers else { return }
        state.layers = layers
        map.clear()
        state.badge?.removeFromSuperview()
        state.badge = nil
        for envelope in layers.envelopes { draw(envelope, on: map) }
        var hasRoute = false
        for segment in layers.segments {
            guard let path = path(segment.points) else { continue }
            let line = GMSPolyline(path: path)
            line.strokeWidth = D.routeWidth
            line.strokeColor = UIColor(Self.gradeColor(segment.gradePercent))
            line.zIndex = 2
            line.map = map
            hasRoute = true
        }
        for rack in layers.racks where rack.coordinate.isValid {
            let marker = GMSMarker(position: rack.coordinate.location)
            marker.isTappable = !riding
            marker.title = rack.title
            marker.userData = rack.optionID
            marker.icon = UIImage(systemName: rack.isRack ? "bicycle.circle.fill" : "mappin.circle.fill",
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: S.xxl))?
                .withTintColor(UIColor(rack.isRack ? P.regen : P.powerDraw), renderingMode: .alwaysOriginal)
            marker.map = map
        }
        if fitPins, let first = layers.racks.first, let last = layers.racks.last,
           first.coordinate != last.coordinate {
            let bounds = GMSCoordinateBounds(coordinate: first.coordinate.location, coordinate: last.coordinate.location)
            map.moveCamera(GMSCameraUpdate.fit(bounds, withPadding: S.xxl))
        }
        if hasRoute && layers.routeKind != .standard {
            state.badge = caution(in: host)
        }
    }

    private func path(_ points: [GeoCoordinate]) -> GMSMutablePath? {
        guard points.count >= 2, points.allSatisfy(\.isValid) else { return nil }
        let path = GMSMutablePath()
        for point in points { path.add(point.location) }
        return path
    }

    static func gradeColor(_ grade: ProvenancedValue<Double>) -> Color {
        guard let value = grade.value, !grade.provenance.isStale else { return P.stale }
        if value > 12 { return P.caution }
        return value < 0 ? P.regen : P.powerDrawAccent
    }

    private func draw(_ envelope: ReachabilityEnvelope, on map: GMSMapView) {
        guard let points = envelope.boundary.value, points.count >= 3,
              let first = points.first, let ring = path(points) else { return }
        if points.last != first { ring.add(first.location) }
        let area = GMSPolygon(path: ring)
        area.fillColor = UIColor(D.reachFill)
        area.strokeWidth = 0
        area.map = map

        let edge = GMSPolyline(path: ring)
        let source = envelope.boundary.provenance
        let color = UIColor(source.isStale ? P.stale : P.powerDrawAccent)
        edge.strokeWidth = D.edgeWidth
        edge.strokeColor = color
        edge.zIndex = 1
        if envelope.dashed {
            edge.spans = GMSStyleSpans(
                ring, [.solidColor(color), .solidColor(UIColor(D.transparent))],
                D.dashMeters, GMSLengthKind.rhumb
            )
        }
        edge.map = map
    }

    private func caution(in host: UIView) -> UIView {
        let mode = layers.routeKind == .betaBicycle ? "Cycling" : "Walking"
        let badge = UIHostingConfiguration {
            Label("\(mode) beta · Check local access", systemImage: "exclamationmark.triangle")
                .font(DesignSystem.Typography.pill).foregroundStyle(P.caution)
                .padding(S.sm).background(P.surface1, in: DesignSystem.Metrics.capsule)
        }.margins(.all, 0).makeContentView()
        badge.isUserInteractionEnabled = false
        badge.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.topAnchor.constraint(equalTo: host.safeAreaLayoutGuide.topAnchor, constant: S.sm),
            badge.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: S.sm),
            badge.trailingAnchor.constraint(lessThanOrEqualTo: host.trailingAnchor, constant: -S.sm)
        ])
        return badge
    }
}

private extension GeoCoordinate {
    var location: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}
