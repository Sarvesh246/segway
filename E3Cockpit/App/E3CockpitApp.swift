import GoogleMaps
import SwiftData
import SwiftUI

@main
struct E3CockpitApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var appState = AppState()

    let modelContainer: ModelContainer

    init() {
        do {
            modelContainer = try ModelContainer(for:
                ParkingSpot.self,
                TripTemplate.self,
                TripRecord.self,
                SegmentStat.self,
                IntelligenceProfile.self,
                VenueBinding.self
            )
        } catch {
            fatalError("Failed to initialize SwiftData ModelContainer: \(error)")
        }

        if let apiKey = AppState().resolveGoogleMapsAPIKey() {
            GMSServices.provideAPIKey(apiKey)
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView(appState: appState)
                .preferredColorScheme(.dark)
        }
        .modelContainer(modelContainer)
        .onChange(of: scenePhase) { _, phase in
            appState.handleScenePhase(phase)
        }
    }
}
