import Security
import SwiftUI

struct RegisterLabView: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing

    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var snapshotA: RegisterSnapshot?
    @State private var snapshotB: RegisterSnapshot?
    @State private var snapshotStatus: ProvenancedValue<String>?
    @State private var changedOnly = false
    @State private var zeroStartResult: ProvenancedValue<String>?
    @State private var vectorDocument: BackupJSONDocument?
    @State private var showVectorExporter = false
    @State private var vectorStatus: String?
    @State private var showImportSheet = false
    @State private var showRepairStep1 = false
    @State private var showRepairStep2 = false
    @State private var repairWarningToken: UUID?
    @State private var repairStatus: String?
    @State private var busy = false

    private var writeLocked: Bool { appState.isWriteLocked }

    private var diffRows: [RegisterDiffRow] {
        guard let a = snapshotA, let b = snapshotB else { return [] }
        let rows = RegisterSnapshot.diff(before: a, after: b)
        return changedOnly ? rows.filter(\.changed) : rows
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: S.xl) {
                    if appState.ride.data.moving {
                        SettingsSection("Riding") {
                            SettingsRow("lock.shield", "Stop completely to change settings", tint: P.caution) {
                                EmptyView()
                            }
                        }
                    }
                    linkMetricsCard
                    snapshotCard
                    zeroStartCard
                    dangerZoneCard
                }
                .padding(S.lg)
            }
            .scrollIndicators(.hidden)
            .background(P.canvas.ignoresSafeArea())
            .foregroundStyle(P.textPrimary)
            .navigationTitle("Register Lab")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(P.canvas, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .buttonStyle(.cockpitPress)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Settings") { appState.activeDrawer = .settings }
                }
            }
            .modifier(ScooterPicker(appState: appState, inLab: true))
            .sheet(isPresented: $showImportSheet) {
                CredentialImportSheet { _ in
                    showImportSheet = false
                    Task { await appState.connectBLE() }
                }
            }
            .fileExporter(
                isPresented: $showVectorExporter,
                document: vectorDocument ?? BackupJSONDocument(),
                contentType: .json,
                defaultFilename: "phase0_test_vectors"
            ) { result in
                switch result {
                case .success: vectorStatus = "Exported Encryption2 vector JSON."
                case .failure(let error): vectorStatus = "Export failed: \(error.localizedDescription)"
                }
            }
            .alert("Force Re-Pair Warning", isPresented: $showRepairStep1) {
                Button("Continue", role: .destructive) { prepareRepairStep2() }
                Button("Cancel", role: .cancel) { repairWarningToken = nil }
            } message: {
                Text("This emits SET_PWD to overwrite the scooter pairing password. Keep the scooter stationary.")
            }
            .alert("Final Confirmation — Emit SET_PWD", isPresented: $showRepairStep2) {
                Button("Execute SET_PWD", role: .destructive) { Task { await executeForceRepair() } }
                Button("Cancel", role: .cancel) { repairWarningToken = nil }
            } message: {
                Text("Step 2 of 2: Only proceed if you are ready to replace the stored BLE pairing key.")
            }
        }
        .obsidianSheetChrome()
    }

    private var linkMetricsCard: some View {
        SettingsSection("Bluetooth session", footer: sessionNote) {
            SettingsRow("antenna.radiowaves.left.and.right", appState.isBLEConnected ? "Connected" : "Offline",
                        tint: appState.isBLEConnected ? P.regen : P.textPrimary) { EmptyView() }
            HStack(spacing: S.lg) {
                metric("Sent", appState.txCounter) { Text("\($0)") }
                metric("Received", appState.rxCounter) { Text("\($0)") }
                metric("Round trip", appState.lastRTTMilliseconds) { Text(String(format: "%.0f ms", $0)) }
            }
            HStack(spacing: S.sm) {
                if appState.isBLEConnected {
                    Button { Task { await appState.releaseToSegwayApp() } } label: {
                        SettingsButtonLabel(title: "Release to Segway app")
                    }
                    .disabled(appState.ride.data.moving)
                } else {
                    Button { Task { await appState.connectBLE() } } label: {
                        SettingsButtonLabel(title: appState.bleManager.isConnecting ? "Connecting…" : "Connect",
                                            kind: .primary)
                    }
                    .disabled(appState.bleManager.isConnecting)
                    Button { showImportSheet = true } label: { SettingsButtonLabel(title: "Import pairing") }
                        .disabled(appState.bleManager.isConnecting)
                }
            }
            .padding(.vertical, S.xs)
        }
    }

    private var sessionNote: String? {
        if let error = appState.lastBLEError { return error }
        return appState.releasePauseUntil.map {
            "Paused for the Segway app until \($0.formatted(date: .omitted, time: .shortened))."
        }
    }

    private var snapshotCard: some View {
        SettingsSection("Register snapshots", footer: snapshotNote) {
            HStack(spacing: S.sm) {
                Button { captureSnapshot(slot: "A") } label: { SettingsButtonLabel(title: "Capture A") }
                    .disabled(!appState.isBLEConnected || busy)
                Button { captureSnapshot(slot: "B") } label: { SettingsButtonLabel(title: "Capture B") }
                    .disabled(!appState.isBLEConnected || busy)
            }
            .padding(.vertical, S.xs)
            if let snapshotStatus { statusText(snapshotStatus) }
            if snapshotA != nil && snapshotB != nil { differences }
            SettingsAction(icon: "square.and.arrow.up", title: "Export encryption test vector",
                           subtitle: vectorStatus, chevron: false) {
                Task { await exportVectorJSON() }
            }
            .disabled(!appState.isBLEConnected)
        }
    }

    private var snapshotNote: String? {
        guard let count = snapshotB?.failed.count ?? snapshotA?.failed.count, count > 0 else { return nil }
        return "\(count) registers didn’t answer and are left out of the comparison."
    }

    private var differences: some View {
        VStack(alignment: .leading, spacing: S.xs) {
            Toggle("Changed only", isOn: $changedOnly).font(SettingsStyle.title).tint(P.regen)
            if diffRows.isEmpty {
                Text("No register differences found.").font(SettingsStyle.detail).foregroundStyle(P.textSecondary)
            }
            ForEach(diffRows) { row in
                HStack(spacing: S.sm) {
                    Text(RegisterSnapshot.label(row.address)).foregroundStyle(P.textSecondary)
                    Text(hex(row.before)).foregroundStyle(P.textSecondary)
                    Text("→").foregroundStyle(P.textTertiary)
                    Text(hex(row.after)).foregroundStyle(row.changed ? P.caution : P.textPrimary)
                    Spacer()
                }
                .font(SettingsStyle.detail.monospacedDigit())
            }
        }
    }

    private var zeroStartCard: some View {
        SettingsSection("Checks", footer: "Reads kick-start speed (0x7F) and traction control (0xF3). Changes nothing.") {
            SettingsAction(icon: "gauge.with.needle", title: "Check kick-start and traction", chevron: false) {
                runZeroStartProbe()
            }
            .disabled(writeLocked || busy)
            if let zeroStartResult { statusText(zeroStartResult) }
        }
    }

    private var dangerZoneCard: some View {
        SettingsSection("Danger zone", footer: repairStatus
            ?? "Replaces the pairing password with SET_PWD. Stationary only, confirmed twice.") {
            SettingsAction(icon: "exclamationmark.triangle", title: "Force re-pair", tint: P.critical) {
                showRepairStep1 = true
            }
            .disabled(writeLocked || busy || appState.controlBusy)
        }
    }

    /// These are lab messages rather than telemetry, so show the reason text itself.
    private func statusText(_ reading: ProvenancedValue<String>) -> some View {
        var text = reading.value ?? "—"
        if case .unavailable(let reason) = reading.provenance { text = reason }
        return Text(text).font(F.detail.monospacedDigit()).foregroundStyle(P.textSecondary)
    }

    private func metric<V: Sendable>(_ label: String, _ reading: ProvenancedValue<V>, format: @escaping (V) -> Text) -> some View {
        let shown = reading.displayed(connected: appState.isBLEConnected)
        return VStack(alignment: .leading, spacing: S.xs) {
            Text(label).font(F.pill).foregroundStyle(P.textSecondary)
            if let value = shown.value {
                format(value)
                    .font(F.detail.monospacedDigit())
                    .foregroundStyle(shown.provenance.isStale ? P.staleText : P.textPrimary)
            } else {
                Text("—").font(F.detail.monospacedDigit()).foregroundStyle(P.textTertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func captureSnapshot(slot: String) {
        guard !busy, appState.isBLEConnected, let actor = appState.bleActor else { return }
        busy = true
        snapshotStatus = .unavailable(reason: "Reading registers for \(slot)…")
        Task {
            defer { busy = false }
            guard let snap = await actor.captureRegisterSnapshot() else {
                snapshotStatus = .unavailable(reason: "Snapshot \(slot) failed")
                return
            }
            if slot == "A" { snapshotA = snap } else { snapshotB = snap }
            snapshotStatus = .measured("Captured \(snap.registers.count) registers (\(slot))", at: snap.capturedAt)
        }
    }

    private func exportVectorJSON() async {
        guard let data = await appState.bleActor?.exportVectorJSON() else {
            vectorStatus = "No Encryption2 read frame captured yet."
            return
        }
        vectorDocument = BackupJSONDocument(data: data)
        showVectorExporter = true
    }

    private func runZeroStartProbe() {
        guard !writeLocked, !busy else { return }
        busy = true
        zeroStartResult = .unavailable(reason: "Checking kick-start & TCS…")
        Task {
            defer { busy = false }
            let settings = await appState.readControllerSettings()
            if let mph = settings?.kickStartMPH {
                let tcs = settings?.tractionControl == true ? "On" : "Off"
                zeroStartResult = .measured("Kick-start \(String(format: "%.1f", mph)) mph · TCS \(tcs)", at: .now)
            } else {
                zeroStartResult = .unavailable(reason: "Controller settings unavailable")
            }
        }
    }

    private func prepareRepairStep2() {
        let unavailable = "Repair unavailable: connect to scooter and ensure stationary state."
        guard !writeLocked else { repairStatus = unavailable; return }
        Task {
            // A repair needs a zero-speed reading taken now, not the last one seen.
            if let actor = appState.bleActor, let session = await actor.session {
                await actor.ensureFreshZeroSpeed(expectedSession: session)
            }
            guard !writeLocked, let uuid = try? KeychainCredentialStore.shared.peripheralUUID(),
                  let actor = appState.bleActor,
                  let token = try? await actor.acknowledgeRepairWarning(device: uuid) else {
                repairStatus = unavailable
                return
            }
            repairWarningToken = token
            showRepairStep2 = true
        }
    }

    private func executeForceRepair() async {
        guard !writeLocked, let token = repairWarningToken, let actor = appState.bleActor else {
            repairWarningToken = nil
            return
        }
        busy = true
        defer {
            repairWarningToken = nil
            busy = false
        }
        do {
            let approval = try await actor.confirmRepair(warning: token)
            var bytes = [UInt8](repeating: 0, count: 16)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
                repairStatus = "Force Re-Pair aborted: secure random generation failed."
                return
            }
            let replacement = Data(bytes)
            // Stage the new password first: a crash after the scooter accepts it must be recoverable.
            try KeychainCredentialStore.shared.setData(replacement, for: .blePwdPending)
            try await appState.bleManager.forceRepair(approval, replacement: replacement, appState: appState)
            repairStatus = "Force Re-Pair succeeded and new pwd saved to Keychain."
        } catch {
            repairStatus = "Force Re-Pair didn’t finish (\(error)). Tap Connect; the app will try both passwords."
        }
    }

    private func hex(_ data: Data) -> String { data.isEmpty ? "—" : data.map { String(format: "%02X", $0) }.joined(separator: " ") }
}
