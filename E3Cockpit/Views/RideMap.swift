import MapKit
import SwiftUI
import Network

/// The phone map and its location marker are independent of the scooter session.
struct RideMap: View {
    typealias Bridge = GoogleMapBridgeView
    private typealias P = DesignSystem.Palette
    var camera: Bridge.Camera
    var tracking = true
    var layers = Bridge.Layers()
    var interactive = true
    var riding = false
    var recenter = 0
    var bottomInset: CGFloat = 0
    var showPosition = false
    var fitPins = false
    var onSelect: ((UUID) -> Void)?
    var useGoogle = false
    @State private var riderPoint: CGPoint?
    @State private var offline = false
    @State private var reload = 0
    @State private var position: MapCameraPosition = .automatic
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func openLocation(_ point: GeoCoordinate) {
        guard point.isValid else { return }
        let item = MKMapItem(location: .init(latitude: point.latitude, longitude: point.longitude), address: nil)
        item.name = "Current location"
        item.openInMaps()
    }

    static func walkBack(to rack: ParkedCardItem) {
        guard rack.coordinate.isValid else { return }
        let item = MKMapItem(location: .init(latitude: rack.coordinate.latitude, longitude: rack.coordinate.longitude),
                             address: nil)
        item.name = rack.title
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
    }

    static func distance(for zoom: Float) -> Double {
        zoom >= 16 ? 440 : 2_000
    }

    var body: some View {
        mapContent
            .id(reload)
            .overlay(alignment: .topTrailing) {
                if offline && riding {
                    Label("Offline", systemImage: "wifi.slash")
                        .font(DesignSystem.Typography.pill).foregroundStyle(P.caution)
                        .padding(DesignSystem.Spacing.sm).background(P.surface1, in: Capsule())
                        .padding(DesignSystem.Spacing.sm)
                }
            }
            .task {
                guard interactive || riding else { return }
                let monitor = NWPathMonitor()
                defer { monitor.cancel() }
                for await path in monitor {
                    guard !Task.isCancelled else { return }
                    if offline && path.status == .satisfied { reload += 1 }
                    offline = path.status == .unsatisfied
                }
            }
    }

    @ViewBuilder private var mapContent: some View {
        if useGoogle && MapsState.shared.isSDKActive && MapsState.shared.hasSavedKey {
            Bridge(camera: camera, tracking: tracking, layers: layers, interactive: interactive,
                   riding: riding, recenter: recenter, bottomInset: bottomInset,
                   showPosition: showPosition, fitPins: fitPins, onSelect: onSelect)
        } else {
            MapReader { proxy in
                nativeMap
                    .onMapCameraChange(frequency: .continuous) { _ in
                        riderPoint = proxy.convert(camera.target.mapPoint, to: .local)
                    }
                    .onChange(of: camera.target) {
                        riderPoint = proxy.convert(camera.target.mapPoint, to: .local)
                    }
                    .overlay(alignment: .topLeading) {
                        if showPosition, let point = riderPoint {
                            // MapKit can hide overlapping annotations. Keep GPS above the rack layer.
                            Circle().fill(P.powerDrawAccent)
                                .overlay(Circle().strokeBorder(P.textPrimary, lineWidth: 3))
                                .frame(width: DesignSystem.Spacing.xl, height: DesignSystem.Spacing.xl)
                                .background(Circle().fill(P.powerDrawAccent.opacity(0.25)).padding(-DesignSystem.Spacing.sm))
                                .position(point)
                                .allowsHitTesting(false)
                                .accessibilityLabel("Your location")
                        }
                    }
                    .clipped()
            }
        }
    }

    private var nativeMap: some View {
        Map(position: $position, interactionModes: interactive ? .all : []) {
            ForEach(layers.envelopes.indices, id: \.self) { index in
                let band = layers.envelopes[index]
                if let points = band.boundary.value, points.count >= 3 {
                    MapPolygon(coordinates: points.map(\.mapPoint))
                        .foregroundStyle(DesignSystem.Dashboard.reachFill)
                        .stroke(band.boundary.provenance.isStale ? P.stale : P.powerDrawAccent,
                                style: StrokeStyle(lineWidth: DesignSystem.Dashboard.edgeWidth,
                                                   dash: band.dashed ? [6, 4] : []))
                }
            }
            ForEach(layers.segments.indices, id: \.self) { index in
                let line = layers.segments[index]
                if line.points.count >= 2 {
                    MapPolyline(coordinates: line.points.map(\.mapPoint))
                        .stroke(line.gradePercent.value == nil ? P.powerDrawAccent : Bridge.gradeColor(line.gradePercent),
                                style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                }
            }
            ForEach(layers.racks.indices, id: \.self) { index in
                let pin = layers.racks[index]
                Annotation(pin.title, coordinate: pin.coordinate.mapPoint) {
                    Button {
                        if let id = pin.optionID { onSelect?(id) }
                    } label: {
                        Image(systemName: pin.isRack ? "bicycle" : "mappin")
                            .foregroundStyle(P.canvas).padding(DesignSystem.Spacing.sm)
                            .background(pin.isRack ? P.regen : P.powerDraw, in: Circle())
                    }.disabled(pin.optionID == nil || onSelect == nil)
                }.annotationTitles(layers.racks.count > 3 ? .hidden : .visible)
            }
        }
        .mapStyle(.standard(elevation: .flat))
        .mapControls { }
        .safeAreaInset(edge: .bottom) { DesignSystem.Dashboard.transparent.frame(height: bottomInset) }
        .onAppear { center(animated: false) }
        .onChange(of: recenter) { center(animated: true) }
        .onChange(of: showPosition) { if showPosition { center(animated: false) } }
        .onChange(of: camera) {
            if tracking && (!position.positionedByUser || !interactive) { center(animated: true) }
        }
    }

    private func center(animated: Bool) {
        guard camera.target.isValid else { return }
        let next: MapCameraPosition
        if fitPins && layers.racks.count > 1 {
            next = .automatic
        } else if !showPosition && layers.racks.isEmpty && layers.segments.isEmpty {
            next = .automatic
        } else {
            next = .camera(MapCamera(centerCoordinate: camera.target.mapPoint,
                                     distance: Self.distance(for: camera.zoom),
                                     heading: camera.bearing, pitch: CGFloat(camera.tilt)))
        }
        withAnimation(animated && !reduceMotion ? .smooth(duration: 0.35) : nil) { position = next }
    }
}

extension GeoCoordinate {
    var mapPoint: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}
