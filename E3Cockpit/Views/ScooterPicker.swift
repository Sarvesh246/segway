import SwiftUI

struct ScooterPicker: ViewModifier {
    let appState: AppState
    let inLab: Bool

    func body(content: Content) -> some View {
        let manager = appState.bleManager
        let visible = Binding(
            get: {
                manager.showingChoices && !appState.ride.data.moving
                    && (inLab ? appState.activeDrawer == .developer : appState.activeDrawer == nil)
            },
            set: { if !$0 { manager.showingChoices = false } }
        )
        content.sheet(isPresented: visible) {
            NearbyScooters(appState: appState)
        }
    }
}

private struct NearbyScooters: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    let appState: AppState
    private var manager: ScooterBLEConnectionManager { appState.bleManager }

    var body: some View {
        let others = manager.discovered.filter { device in
            device.name != nil && !manager.choices.contains(where: { $0.id == device.id })
        }
        NavigationStack {
            List {
                Section {
                    Text("Only choose your own scooter. Segway + checks its serial before authentication.")
                        .foregroundStyle(P.textSecondary)
                    ForEach(manager.choices) { device in row(device) }
                    if manager.choices.isEmpty {
                        Text("No recognized scooter. Wake it and close Segway Mobility on nearby phones.")
                    }
                }.drawerRows()
                if !others.isEmpty {
                    DisclosureGroup("Other Bluetooth names") {
                        ForEach(others) { device in row(device) }
                    }.drawerRows()
                }
                Button {
                    connect(nil)
                } label: {
                    Label("Scan again", systemImage: "arrow.clockwise").gloveTapTarget()
                }.drawerRows()
            }
            .scrollContentBackground(.hidden).scrollIndicators(.hidden)
            .background(P.canvas).font(F.detail).monospacedDigit()
            .navigationTitle("Nearby scooters").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { manager.showingChoices = false }
                }
            }
        }
        .tint(P.powerDrawAccent)
        .preferredColorScheme(.dark)
    }

    private func row(_ device: DiscoveredScooter) -> some View {
        Button { connect(device.id) } label: {
            HStack {
                Text(device.name ?? "Unnamed device").privacySensitive()
                Spacer()
                Text(String(device.id.uuidString.suffix(4))).font(F.pill).foregroundStyle(P.textSecondary)
                Image(systemName: "chevron.right")
            }.gloveTapTarget()
        }
    }

    private func connect(_ id: UUID?) {
        manager.showingChoices = false
        guard !appState.ride.data.moving else { return }
        Task { await appState.connectBLE(to: id) }
    }
}
