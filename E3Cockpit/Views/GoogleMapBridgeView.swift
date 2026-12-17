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
    }

    var camera: Camera
    var cameraController: NavigationCameraController? = nil
    var tracking = true
    var layers = Layers()
    var interactive = true
    var riding = false
    var recenter = 0
    var bottomInset: CGFloat = 0
    var showPosition = false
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
        var badge: UIView?
        var tileErrorPill: UIView?
        var rider: GMSMarker?
        var camera: Camera?
        var recenter = 0
        var userPanned = false
        var didFinishTiles = false
        var layers: Layers?

        func mapView(_ mapView: GMSMapView, didTap marker: GMSMarker) -> Bool {
            guard let id = marker.userData as? UUID, let select else { return false }
            select(id)
            return true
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
        let map = GMSMapView(options: options)
        map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        map.overrideUserInterfaceStyle = .dark
        if let style = Self.validatedObsidianStyle() {
            map.mapStyle = style
        } else {
            map.mapType = .normal
        }
        map.isBuildingsEnabled = true
        map.isMyLocationEnabled = true
        map.delegate = context.coordinator
        pin(map, inside: host)
        context.coordinator.map = map

        let diag = overlayPill(
            "Loading Google tiles · Check Bundle ID if blank",
            icon: "map", tint: P.textSecondary, in: host
        )
        diag.isHidden = true
        context.coordinator.tileErrorPill = diag
        let coord = context.coordinator
        Task { @MainActor [weak diag, weak coord] in
            try? await Task.sleep(for: .seconds(4))
            guard let diag, let coord, !coord.didFinishTiles else { return }
            diag.isHidden = false
        }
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
        if camera.target.isValid, state.camera == nil || recentered || (tracking && autoFollow && state.camera != camera) {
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
            let mode = layers.routeKind == .betaBicycle ? "Cycling" : "Walking"
            state.badge = overlayPill("\(mode) beta · Check local access",
                                      icon: "exclamationmark.triangle", tint: P.caution, in: host)
        }
    }

    private func updateRiderMarker(in state: Coordinator, map: GMSMapView) {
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
}
