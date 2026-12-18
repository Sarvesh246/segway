import SwiftUI

/// Confirms a `segwayplus://` link before it touches the scooter.
struct LinkApprovalDialog: ViewModifier {
    @Bindable var appState: AppState

    private var title: String {
        appState.pendingLinkRoute == .campusPreset ? "Apply the Campus preset?" : "Wake your scooter?"
    }

    func body(content: Content) -> some View {
        content.confirmationDialog(
            title,
            isPresented: Binding(
                get: { appState.pendingLinkRoute != nil && !appState.ride.data.moving },
                set: { if !$0 { appState.pendingLinkRoute = nil } }
            ),
            titleVisibility: .visible,
            presenting: appState.pendingLinkRoute
        ) { route in
            Button(route == .campusPreset ? "Apply preset" : "Wake scooter") {
                Task { await SegwayPlusDeepLinkCoordinator.shared.dispatch(route, on: appState) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("A link asked to change your scooter.")
        }
    }
}
