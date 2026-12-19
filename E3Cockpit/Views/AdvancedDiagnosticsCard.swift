import SwiftUI

/// The developer corner: connection facts on demand and the way into Register Lab.
struct AdvancedDiagnosticsCard: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing

    let appState: AppState
    @State private var expanded = false
    @State private var snapshot = BLEDiagnosticStore.shared.snapshot()
    @State private var exportReport = ""

    var body: some View {
        SettingsSection("Developer") {
            SettingsAction(icon: "stethoscope", title: "Connection diagnostics",
                           value: expanded ? "Hide" : "Show", chevron: false) {
                expanded.toggle()
                if expanded { refresh() }
            }
            if expanded { details }
            SettingsAction(icon: "chevron.left.forwardslash.chevron.right", title: "Register Lab") {
                appState.activeDrawer = .developer
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: S.sm) {
            row("Phase", snapshot.phase.rawValue)
            row("Disconnected by", snapshot.disconnectOrigin)
            row("Signal", snapshot.rssiDBm.map { "\($0) dBm" } ?? "Unavailable")
            row("Round trip", snapshot.rttMs.map { String(format: "%.0f ms", $0) } ?? "Unavailable")
            row("Timeouts in a row", "\(snapshot.consecutiveTimeouts)")
            row("Reconnects", "\(snapshot.reconnectCount)")
            row("Power state", snapshot.lastPowerState)
            row("Last mode read", snapshot.lastModeRead)
            row("Last command", "\(snapshot.lastCommandCategory) → \(snapshot.lastCommandOutcome)")
            row("Map tiles", MapsState.shared.tileStatus.rawValue)
            row("Bundle ID", MapsState.installedBundleID)
            HStack(spacing: S.sm) {
                Button { refresh() } label: { SettingsButtonLabel(title: "Refresh") }
                ShareLink(item: exportReport) { SettingsButtonLabel(title: "Export") }
                Button {
                    BLEDiagnosticStore.shared.clear()
                    refresh()
                } label: {
                    SettingsButtonLabel(title: "Clear")
                }
            }
            .padding(.top, S.xs)
        }
        .padding(.vertical, S.xs)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(P.textSecondary)
            Spacer(minLength: S.sm)
            Text(value).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
        .font(SettingsStyle.detail)
    }

    private func refresh() {
        snapshot = BLEDiagnosticStore.shared.snapshot()
        let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let bld = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
        let maps = MapsState.shared
        let mapSummary = "provider=\(maps.provider.rawValue), key=\(maps.hasSavedKey), sdk=\(maps.isSDKActive), tiles=\(maps.tileStatus.rawValue)"
        let gpsSummary = appState.ride.showPosition ? "Active fix" : "Unavailable"
        let speechSummary = appState.ride.speechCoordinator.settings.mode.label
        exportReport = BLEDiagnosticStore.shared.exportText(
            appVersion: ver, build: bld, mapSummary: mapSummary, gpsSummary: gpsSummary, speechSummary: speechSummary
        )
    }
}
