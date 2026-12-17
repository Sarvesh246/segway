import GoogleMaps
import OSLog
import SwiftData
import SwiftUI

@main
struct E3CockpitApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var appState = AppState()

    @State private var modelContainer = Self.openStore()
    private let gmsServices: (any NSObjectProtocol)?

    init() {
        if MapsState.shared.ensureSDKActivated({ GMSServices.provideAPIKey($0) }) {
            self.gmsServices = GMSServices.sharedServices()
        } else {
            self.gmsServices = nil
        }
    }

    private static func openStore() -> ModelContainer? {
        do {
            // A fresh install may not have the parent directory for default.store yet.
            _ = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                            appropriateFor: nil, create: true)
            return try ModelContainer(for:
                ParkingSpot.self,
                TripTemplate.self,
                TripRecord.self,
                SegmentStat.self,
                IntelligenceProfile.self,
                VenueBinding.self
            )
        } catch {
            Logger(subsystem: "com.e3cockpit.app", category: "Storage")
                .error("Failed to open ride database: \(String(describing: error), privacy: .private)")
            return nil
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if let modelContainer {
                    RootView(appState: appState)
                        .modelContainer(modelContainer)
                } else {
                    ContentUnavailableView {
                        Label("Ride data unavailable", systemImage: "externaldrive.badge.exclamationmark")
                    } description: {
                        Text("Couldn’t open local storage. Unlock your phone and check available storage before retrying.")
                    } actions: {
                        Button("Retry") { modelContainer = Self.openStore() }
                            .gloveTapTarget()
                    }
                }
            }
            .preferredColorScheme(.dark)
            .scrollIndicators(.hidden)
        }
        .onChange(of: scenePhase) { _, phase in
            appState.handleScenePhase(phase)
        }
    }
}
