import MapKit
import Network
import SwiftUI

/// The phone map and its location marker are independent of the scooter session.
struct RideMap: View {
    typealias Bridge = GoogleMapBridgeView
    private typealias P = DesignSystem.Palette
    var camera: Bridge.Camera
    var cameraController: NavigationCameraController? = nil
    var tracking = true
    var layers = Bridge.Layers()
    var interactive = true
    var riding = false
    var recenter = 0
    var bottomInset: CGFloat = 0
    var riderPosition: GeoCoordinate? = nil
    var fitPins = false
    var onSelect: ((UUID) -> Void)?
    var onUserGesture: (() -> Void)? = nil
    var useGoogle: Bool? = nil
    @State private var mapsState = MapsState.shared
    @State private var offline = false
    @State private var reload = 0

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

    private var shouldUseGoogle: Bool {
        useGoogle != false && mapsState.usesGoogle
    }

    var body: some View {
        mapContent
            .id("\(reload)-\(shouldUseGoogle)-\(mapsState.keyVersion)")
            .overlay(alignment: .center) {
                if offline && interactive && !riding {
                    Label("Offline", systemImage: "wifi.slash")
                        .font(DesignSystem.Typography.pill).foregroundStyle(P.caution)
                        .padding(DesignSystem.Spacing.sm).background(P.surface1, in: Capsule())
                        .padding(DesignSystem.Spacing.sm)
                } else if shouldUseGoogle && mapsState.tileStatus == .timedOut && interactive && !riding {
                    googleTimeoutCard
                }
            }
            .task(id: interactive || riding) {
                guard interactive || riding else { return }
                let monitor = NWPathMonitor()
                defer { monitor.cancel() }
                for await path in monitor {
                    guard !Task.isCancelled else { return }
                    // Both map SDKs refetch tiles themselves; rebuilding would lose pan and zoom.
                    offline = path.status == .unsatisfied
                }
            }
    }

    private var googleTimeoutCard: some View {
        VStack(spacing: DesignSystem.Spacing.sm) {
            Label("Google Maps couldn’t load", systemImage: "exclamationmark.triangle")
                .font(DesignSystem.Typography.detail.bold()).foregroundStyle(P.caution)
            Text(MapsState.bundleIDMatchesCanonical
                 ? "Check your Google API key, enabled Maps SDK for iOS, billing, and internet connection."
                 : "This sideloaded build uses bundle ID \(MapsState.installedBundleID). Add it to your Google API key’s iOS restrictions in Google Cloud.")
                .font(DesignSystem.Typography.pill).foregroundStyle(P.textSecondary)
                .multilineTextAlignment(.center)
            HStack(spacing: DesignSystem.Spacing.sm) {
                Button("Retry") {
                    mapsState.tileStatus = .loading
                    reload += 1
                }
                .foregroundStyle(P.powerDrawAccent).gloveTapTarget()
                Button("Use Apple Maps") {
                    mapsState.temporaryAppleFallback = true
                }
                .foregroundStyle(P.textPrimary).gloveTapTarget()
            }
        }
        .padding(DesignSystem.Spacing.md)
        .background(P.surface1.opacity(0.96), in: RoundedRectangle(cornerRadius: DesignSystem.Metrics.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: DesignSystem.Metrics.cardRadius).strokeBorder(P.hairline, lineWidth: 1))
        .padding(DesignSystem.Spacing.lg)
    }

    @ViewBuilder private var mapContent: some View {
        if shouldUseGoogle {
            GoogleMapBridgeView(
                camera: camera,
                cameraController: cameraController,
                tracking: tracking,
                layers: layers,
                interactive: interactive,
                riding: riding,
                recenter: recenter,
                bottomInset: bottomInset,
                riderPosition: riderPosition,
                fitPins: fitPins,
                onSelect: onSelect,
                onUserGesture: onUserGesture
            )
        } else {
            AppleMapBridgeView(
                camera: camera,
                cameraController: cameraController,
                tracking: tracking,
                layers: layers,
                interactive: interactive,
                riding: riding,
                recenter: recenter,
                bottomInset: bottomInset,
                riderPosition: riderPosition,
                fitPins: fitPins,
                onSelect: onSelect,
                onUserGesture: onUserGesture
            )
        }
    }
}

extension GeoCoordinate {
    var mapPoint: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}
