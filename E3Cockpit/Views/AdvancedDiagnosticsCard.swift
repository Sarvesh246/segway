import SwiftUI

struct AdvancedDiagnosticsCard: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    let appState: AppState
    @State private var expanded = false
    @State private var snapshot = BLEDiagnosticStore.shared.snapshot()
    @State private var exportReport = ""

    var body: some View {
        VStack(alignment: .leading, spacing: S.md) {
            Button {
                withAnimation { expanded.toggle() }
                if expanded { refresh() }
            } label: {
                HStack {
                    Label("Advanced Diagnostics", systemImage: "stethoscope").font(F.reading)
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .foregroundStyle(P.textSecondary)
                }
                .gloveTapTarget()
            }

            if expanded {
                VStack(alignment: .leading, spacing: S.xs) {
                    row("BLE Phase", snapshot.phase.rawValue)
                    row("Disconnect Origin", snapshot.disconnectOrigin)
                    row("RSSI", snapshot.rssiDBm.map { "\($0) dBm" } ?? "Unavailable")
                    row("RTT", snapshot.rttMs.map { String(format: "%.0f ms", $0) } ?? "Unavailable")
                    row("Consecutive Timeouts", "\(snapshot.consecutiveTimeouts)")
                    row("Reconnects", "\(snapshot.reconnectCount)")
                    row("Power State", snapshot.lastPowerState)
                    row("Last Mode Read", snapshot.lastModeRead)
                    row("Last Command", "\(snapshot.lastCommandCategory) → \(snapshot.lastCommandOutcome)")
                    row("Map Tiles", MapsState.shared.tileStatus.rawValue)
                    row("Bundle ID", MapsState.installedBundleID)
                }
                .font(F.pill)

                HStack(spacing: S.sm) {
                    Button("Refresh") { refresh() }
                        .foregroundStyle(P.powerDrawAccent).gloveTapTarget()
                    ShareLink(item: exportReport) {
                        Label("Export", systemImage: "square.and.arrow.up")
                            .foregroundStyle(P.powerDrawAccent).gloveTapTarget()
                    }
                    Spacer()
                    Button("Clear") {
                        BLEDiagnosticStore.shared.clear()
                        refresh()
                    }
                    .foregroundStyle(P.caution).gloveTapTarget()
                }
            }
        }
        .cockpitCard()
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(P.textSecondary)
            Spacer()
            Text(value).foregroundStyle(P.textPrimary).lineLimit(1)
        }
    }

    private func refresh() {
        snapshot = BLEDiagnosticStore.shared.snapshot()
        let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.2.4"
        let bld = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "12"
        let maps = MapsState.shared
        let mapSummary = "provider=\(maps.provider.rawValue), key=\(maps.hasSavedKey), sdk=\(maps.isSDKActive), tiles=\(maps.tileStatus.rawValue)"
        let gpsSummary = appState.ride.showPosition ? "Active fix" : "Unavailable"
        let speechSummary = appState.ride.speechCoordinator.settings.mode.label
        exportReport = BLEDiagnosticStore.shared.exportText(
            appVersion: ver, build: bld, mapSummary: mapSummary, gpsSummary: gpsSummary, speechSummary: speechSummary
        )
    }
}
