import MapKit
import SwiftUI

@MainActor
struct AppleMapBridgeView: UIViewRepresentable {
    private typealias P = DesignSystem.Palette
    private typealias D = DesignSystem.Dashboard
    private typealias S = DesignSystem.Spacing

    var camera: GoogleMapBridgeView.Camera
    var cameraController: NavigationCameraController?
    var tracking = true
    var layers = GoogleMapBridgeView.Layers()
    var interactive = true
    var riding = false
    var recenter = 0
    var bottomInset: CGFloat = 0
    var riderPosition: GeoCoordinate? = nil
    var fitPins = false
    var onSelect: ((UUID) -> Void)?
    var onUserGesture: (() -> Void)?

    final class PinAnnotation: NSObject, MKAnnotation {
        let coordinate: CLLocationCoordinate2D
        let title: String?
        let optionID: UUID?
        let isRack: Bool
        init(rack: GoogleMapBridgeView.Rack) {
            self.coordinate = rack.coordinate.mapPoint
            self.title = rack.title
            self.optionID = rack.optionID
            self.isRack = rack.isRack
        }
    }

    final class StyledPolyline: MKPolyline {
        var strokeColor: UIColor = UIColor(DesignSystem.Palette.powerDrawAccent)
    }

    final class StyledPolygon: MKPolygon {
        var dashed = false
        var isStale = false
    }

    @MainActor final class Coordinator: NSObject, MKMapViewDelegate {
        var select: ((UUID) -> Void)?
        var onUserGesture: (() -> Void)?
        var cameraController: NavigationCameraController?
        var camera: GoogleMapBridgeView.Camera?
        var layers: GoogleMapBridgeView.Layers?
        var recenter = 0
        var userPanned = false
        var programmaticChange = false
        var rider: MKPointAnnotation?
        var rackTier: RideMap.RackTier = .standard

        func updateRider(_ point: GeoCoordinate?, on map: MKMapView) {
            guard let point, point.isValid else {
                if let rider { map.removeAnnotation(rider) }
                rider = nil
                return
            }
            if let rider {
                rider.coordinate = point.mapPoint
            } else {
                let marker = MKPointAnnotation()
                marker.coordinate = point.mapPoint
                marker.title = "Your location"
                rider = marker
                map.addAnnotation(marker)
            }
        }

        private func isManipulating(_ view: UIView) -> Bool {
            view.gestureRecognizers?.contains { $0.state == .began || $0.state == .changed } == true
                || view.subviews.contains { isManipulating($0) }
        }

        func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            guard !programmaticChange else { return }
            if isManipulating(mapView) {
                userPanned = true
                cameraController?.pauseAutoFollow()
                onUserGesture?()
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            if let poly = overlay as? StyledPolygon {
                let r = MKPolygonRenderer(polygon: poly)
                r.fillColor = UIColor(D.reachFill)
                r.strokeColor = UIColor(poly.isStale ? P.stale : P.powerDrawAccent)
                r.lineWidth = 1.5
                if poly.dashed { r.lineDashPattern = [6, 5] }
                return r
            }
            if let line = overlay as? StyledPolyline {
                let r = MKPolylineRenderer(polyline: line)
                r.strokeColor = line.strokeColor
                r.lineWidth = D.routeWidth
                r.lineCap = .round
                r.lineJoin = .round
                return r
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            let tier = RideMap.RackTier(appleDistance: mapView.camera.centerCoordinateDistance)
            guard tier != rackTier else { return }
            rackTier = tier
            for annotation in mapView.annotations {
                guard let pin = annotation as? PinAnnotation, pin.isRack,
                      let view = mapView.view(for: pin) else { continue }
                view.image = tier.icon
                view.centerOffset = .zero
            }
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: any MKAnnotation) -> MKAnnotationView? {
            if let rider, annotation === rider {
                let view = MKAnnotationView(annotation: rider, reuseIdentifier: nil)
                view.image = RideMap.riderIcon
                view.centerOffset = .zero
                view.isEnabled = false
                view.displayPriority = .required
                view.zPriority = .max
                view.accessibilityLabel = "Your location"
                return view
            }
            guard let pin = annotation as? PinAnnotation else { return nil }
            let id = "e3pin"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: id)
                ?? MKAnnotationView(annotation: annotation, reuseIdentifier: id)
            view.annotation = annotation
            view.canShowCallout = false
            view.centerOffset = .zero
            view.image = pin.isRack ? rackTier.icon : RideMap.destinationIcon
            view.accessibilityLabel = pin.title
            return view
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            mapView.deselectAnnotation(view.annotation, animated: false)
            if let pin = view.annotation as? PinAnnotation, let id = pin.optionID { select?(id) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 320, height: 320))
        map.overrideUserInterfaceStyle = .dark
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        map.preferredConfiguration = config
        map.showsCompass = false
        map.showsScale = false
        map.showsBuildings = true
        map.showsUserLocation = false
        map.delegate = context.coordinator
        return map
    }

    func updateUIView(_ map: MKMapView, context: Context) {
        let c = context.coordinator
        c.select = interactive && !riding ? onSelect : nil
        c.onUserGesture = onUserGesture
        c.cameraController = cameraController
        map.isScrollEnabled = interactive
        map.isZoomEnabled = interactive
        map.isRotateEnabled = interactive
        map.isPitchEnabled = interactive
        c.updateRider(riderPosition, on: map)
        map.layoutMargins = UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)

        let recentered = c.recenter != recenter
        if recentered {
            c.recenter = recenter
            c.userPanned = false
        }
        let autoFollow = cameraController?.isAutoFollowing ?? !c.userPanned
        if camera.shouldMove(from: c.camera, recentered: recentered, tracking: tracking, following: autoFollow) {
            let mkCam = MKMapCamera(
                lookingAtCenter: camera.target.mapPoint,
                fromDistance: camera.appleDistance ?? RideMap.distance(for: camera.zoom),
                pitch: CGFloat(camera.tilt),
                heading: camera.bearing
            )
            c.programmaticChange = true
            map.setCamera(mkCam, animated: c.camera != nil)
            c.programmaticChange = false
            c.camera = camera
        }

        guard c.layers != layers else { return }
        c.layers = layers
        map.removeOverlays(map.overlays)
        map.removeAnnotations(map.annotations.filter { $0 is PinAnnotation })
        for env in layers.envelopes {
            guard let pts = env.boundary.value, pts.count >= 3, pts.allSatisfy(\.isValid) else { continue }
            var coords = pts.map(\.mapPoint)
            let poly = StyledPolygon(coordinates: &coords, count: coords.count)
            poly.dashed = env.dashed
            poly.isStale = env.boundary.provenance.isStale
            map.addOverlay(poly, level: .aboveRoads)
        }
        for seg in layers.segments where seg.points.count >= 2 && seg.points.allSatisfy(\.isValid) {
            var coords = seg.points.map(\.mapPoint)
            let line = StyledPolyline(coordinates: &coords, count: coords.count)
            line.strokeColor = UIColor(GoogleMapBridgeView.gradeColor(seg.gradePercent))
            map.addOverlay(line, level: .aboveRoads)
        }
        let pins = layers.racks.filter(\.coordinate.isValid).map { PinAnnotation(rack: $0) }
        c.rackTier = RideMap.RackTier(appleDistance: map.camera.centerCoordinateDistance)
        map.addAnnotations(pins)
        if fitPins {
            let bounds = layers.fitPoints.reduce(MKMapRect.null) { rect, point in
                rect.union(MKMapRect(origin: MKMapPoint(point.mapPoint), size: MKMapSize(width: 1, height: 1)))
            }
            guard !bounds.isNull, bounds.width > 1 || bounds.height > 1 else { return }
            c.programmaticChange = true
            map.setVisibleMapRect(bounds, edgePadding: UIEdgeInsets(top: S.xxl, left: S.xxl,
                bottom: DesignSystem.Metrics.minimumTouchTarget, right: S.xxl), animated: false)
            c.programmaticChange = false
        }
    }
}
