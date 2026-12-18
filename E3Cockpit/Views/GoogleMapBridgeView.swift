import GoogleMaps
import SwiftUI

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
        var appleDistance: Double? = nil

        func shouldMove(from previous: Self?, recentered: Bool, tracking: Bool, following: Bool) -> Bool {
            target.isValid && (previous == nil || recentered || (tracking && following && previous != self))
        }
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
        var envelopes: [ReachabilityEnvelope] = []
        var racks: [Rack] = []

        var fitPoints: [GeoCoordinate] {
            (segments.flatMap(\.points) + racks.map(\.coordinate)).filter(\.isValid)
        }
    }

    var camera: Camera
    var cameraController: NavigationCameraController? = nil
    var tracking = true
    var layers = Layers()
    var interactive = true
    var riding = false
    var recenter = 0
    var bottomInset: CGFloat = 0
    var riderPosition: GeoCoordinate? = nil
    var fitPins = false
    var onSelect: ((UUID) -> Void)?
    var onUserGesture: (() -> Void)?

    static var configured: Bool {
        MapsState.shared.ensureSDKActivated { GMSServices.provideAPIKey($0) }
    }

    @MainActor final class Coordinator: NSObject, @preconcurrency GMSMapViewDelegate {
        var select: ((UUID) -> Void)?
        var onUserGesture: (() -> Void)?
        var cameraController: NavigationCameraController?
        var map: GMSMapView?
        var tileErrorPill: UIView?
        var rider: GMSMarker?
        var camera: Camera?
        var recenter = 0
        var userPanned = false
        var didFinishTiles = false
        var layers: Layers?
        var overlays: [GMSOverlay] = []
        var rackMarkers: [GMSMarker] = []
        var rackTier: RideMap.RackTier = .standard
        var timeout: Task<Void, Never>?
        /// Only full maps report app-wide tile health; thumbnails come and go.
        var reportsStatus = false

        func mapView(_ mapView: GMSMapView, didTap marker: GMSMarker) -> Bool {
            guard let id = marker.userData as? UUID, let select else { return false }
            select(id)
            return true
        }

        func mapView(_ mapView: GMSMapView, didChange position: GMSCameraPosition) {
            let tier = RideMap.RackTier(googleZoom: position.zoom)
            guard tier != rackTier else { return }
            rackTier = tier
            for marker in rackMarkers {
                marker.icon = tier.icon
            }
        }

        func mapView(_ mapView: GMSMapView, willMove gesture: Bool) {
            if gesture {
                userPanned = true
                cameraController?.pauseAutoFollow()
                onUserGesture?()
            }
        }

        func mapViewDidFinishTileRendering(_ mapView: GMSMapView) {
            didFinishTiles = true
            tileErrorPill?.isHidden = true
            timeout?.cancel()
            if reportsStatus { MapsState.shared.tileStatus = .rendered }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 320))
        host.backgroundColor = UIColor(P.canvas)
        guard Self.configured else {
            let text = MapsState.shared.needsRestartForNewKey
                ? "Key saved — restart app once to activate Google Maps"
                : "Google Maps key required — add in Settings"
            let pill = overlayPill(text, icon: "exclamationmark.triangle", tint: P.caution, in: host)
            context.coordinator.tileErrorPill = pill
            return host
        }
        let options = GMSMapViewOptions()
        options.frame = host.bounds
        let initialTarget = camera.target.isValid
            ? camera.target.location
            : CLLocationCoordinate2D(latitude: 30.6151563, longitude: -96.3428973)
        options.camera = GMSCameraPosition(target: initialTarget, zoom: camera.zoom, bearing: camera.bearing, viewingAngle: camera.tilt)
        let map = GMSMapView(options: options)
        map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        map.overrideUserInterfaceStyle = .dark
        if let style = Self.validatedObsidianStyle() {
            map.mapStyle = style
        } else {
            map.mapType = .normal
        }
        map.isBuildingsEnabled = true
        map.isMyLocationEnabled = false
        map.delegate = context.coordinator
        pin(map, inside: host)
        context.coordinator.map = map
        context.coordinator.reportsStatus = interactive || riding
        if context.coordinator.reportsStatus { MapsState.shared.tileStatus = .loading }

        let diag = overlayPill(
            "Loading Google Maps…",
            icon: "map", tint: P.textSecondary, in: host
        )
        diag.isHidden = !interactive && !riding
        context.coordinator.tileErrorPill = diag
        let coord = context.coordinator
        coord.timeout = Task { @MainActor [weak diag, weak coord] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            guard let diag, let coord, !coord.didFinishTiles else { return }
            diag.isHidden = true
            if coord.reportsStatus { MapsState.shared.tileStatus = .timedOut }
        }
        return host
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.timeout?.cancel()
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
        state.onUserGesture = onUserGesture
        state.cameraController = cameraController
        map.settings.setAllGesturesEnabled(interactive)
        map.settings.compassButton = interactive && !riding
        if map.padding.bottom != bottomInset {
            map.padding = UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
        }
        let recentered = state.recenter != recenter
        if recentered { state.userPanned = false }
        let autoFollow = cameraController?.isAutoFollowing ?? !state.userPanned
        // A fitted preview frames itself from its pins; moving the camera first would jump twice.
        if !fitPins, camera.shouldMove(from: state.camera, recentered: recentered, tracking: tracking, following: autoFollow) {
            state.recenter = recenter
            let position = GMSCameraPosition(
                target: camera.target.location, zoom: camera.zoom,
                bearing: camera.bearing, viewingAngle: camera.tilt
            )
            if state.camera == nil { map.camera = position }
            else { map.animate(to: position) }
            state.camera = camera
        }
        defer { updateRiderMarker(in: state, map: map) }
        guard state.layers != layers else { return }
        state.layers = layers
        // Remove only route overlays so the rider marker doesn't flicker.
        for overlay in state.overlays { overlay.map = nil }
        state.overlays = []
        state.rackMarkers = []
        state.rackTier = RideMap.RackTier(googleZoom: map.camera.zoom)
        for envelope in layers.envelopes { state.overlays += draw(envelope, on: map) }
        for segment in layers.segments {
            guard let path = path(segment.points) else { continue }
            let line = GMSPolyline(path: path)
            line.strokeWidth = D.routeWidth
            line.strokeColor = UIColor(Self.gradeColor(segment.gradePercent))
            line.zIndex = 2
            line.map = map
            state.overlays.append(line)
        }
        for rack in layers.racks where rack.coordinate.isValid {
            let marker = GMSMarker(position: rack.coordinate.location)
            marker.isTappable = !riding
            marker.title = rack.title
            marker.userData = rack.optionID
            marker.icon = rack.isRack ? state.rackTier.icon : RideMap.destinationIcon
            marker.groundAnchor = CGPoint(x: 0.5, y: 0.5)
            marker.map = map
            state.overlays.append(marker)
            if rack.isRack { state.rackMarkers.append(marker) }
        }
        if fitPins, let line = path(layers.fitPoints) {
            let bounds = GMSCoordinateBounds(path: line)
            let padding = UIEdgeInsets(top: S.xxl, left: S.xxl,
                                       bottom: DesignSystem.Metrics.minimumTouchTarget, right: S.xxl)
            map.moveCamera(GMSCameraUpdate.fit(bounds, with: padding))
        }
    }

    private func updateRiderMarker(in state: Coordinator, map: GMSMapView) {
        if let riderPosition, riderPosition.isValid {
            if state.rider == nil {
                let marker = GMSMarker(position: riderPosition.location)
                marker.icon = RideMap.riderIcon
                marker.groundAnchor = CGPoint(x: 0.5, y: 0.5)
                marker.isTappable = false
                marker.zIndex = 3
                state.rider = marker
            }
            state.rider?.position = riderPosition.location
            state.rider?.map = map
        } else {
            state.rider?.map = nil
        }
    }
}
