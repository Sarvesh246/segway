import Security
import SwiftUI

struct RegisterLabView: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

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
                VStack(alignment: .leading, spacing: S.lg) {
                    if appState.ride.data.moving {
                        Label("Stop completely to change settings", systemImage: "lock.shield")
                            .font(F.detail)
                            .foregroundStyle(P.caution)
                            .cockpitCard()
                    }
                    linkMetricsCard
                    MapsSetupCard()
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
        VStack(alignment: .leading, spacing: S.sm) {
            HStack {
                Text("BLE Session").font(F.reading)
                Spacer()
                Text(appState.isBLEConnected ? "Connected" : "Offline")
                    .font(F.pill)
                    .foregroundStyle(appState.isBLEConnected ? P.regen : P.staleText)
            }
            HStack(spacing: S.lg) {
                metric("TX", appState.txCounter) { Text("\($0)") }
                metric("RX", appState.rxCounter) { Text("\($0)") }
                metric("RTT", appState.lastRTTMilliseconds) { Text(String(format: "%.1f ms", $0)) }
            }
            if let until = appState.releasePauseUntil {
                Text("Segway pause until \(until.formatted(date: .omitted, time: .shortened))")
                    .font(F.pill).foregroundStyle(P.caution).monospacedDigit()
            }
            if let err = appState.lastBLEError {
                Text(err).font(F.pill).foregroundStyle(P.caution)
            }
            HStack(spacing: S.sm) {
                if appState.isBLEConnected {
                    labButton("Release to Segway App", tint: P.powerDrawAccent) { Task { await appState.releaseToSegwayApp() } }
                        .disabled(appState.ride.data.moving)
                } else {
                    labButton(appState.bleManager.isConnecting ? "Connecting..." : "Connect BLE", tint: P.powerDrawAccent) {
                        Task { await appState.connectBLE() }
                    }
                    .disabled(appState.bleManager.isConnecting)
                }
                labButton("Import link or QR", tint: P.textPrimary) { showImportSheet = true }
                    .disabled(appState.bleManager.isConnecting || appState.isBLEConnected)
            }
        }
        .cockpitCard()
    }

    private var snapshotCard: some View {
        VStack(alignment: .leading, spacing: S.sm) {
            Text("ESC Register Snapshot A vs. B").font(F.reading)
            HStack(spacing: S.sm) {
                labButton("Capture A", tint: P.powerDrawAccent) { captureSnapshot(slot: "A") }
                    .disabled(!appState.isBLEConnected || busy)
                labButton("Capture B", tint: P.powerDrawAccent) { captureSnapshot(slot: "B") }
                    .disabled(!appState.isBLEConnected || busy)
            }
            if let snapshotStatus { statusText(snapshotStatus) }
            if let count = snapshotB?.failed.count ?? snapshotA?.failed.count, count > 0 {
                Text("\(count) registers didn’t answer and are left out of the comparison.")
                    .font(F.pill)
                    .foregroundStyle(P.textSecondary)
            }
            if snapshotA != nil && snapshotB != nil {
                Toggle("Changed only", isOn: $changedOnly)
                    .font(F.pill)
                    .tint(P.regen)
                if diffRows.isEmpty {
                    Text("No register differences found.")
                        .font(F.pill)
                        .foregroundStyle(P.textSecondary)
                } else {
                    VStack(alignment: .leading, spacing: S.xs) {
                        ForEach(diffRows) { row in
                            HStack(spacing: S.sm) {
                                Text(RegisterSnapshot.label(row.address)).foregroundStyle(P.textSecondary)
                                Text(hex(row.before)).foregroundStyle(P.textSecondary)
                                Text("→").foregroundStyle(P.textTertiary)
                                Text(hex(row.after)).foregroundStyle(row.changed ? P.caution : P.textPrimary)
                                Spacer()
                            }
                            .font(F.pill.monospacedDigit())
                        }
                    }
                    .padding(S.sm)
                    .background(P.surface2, in: RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous))
                }
            }
            labButton("Export Encryption2 Vector JSON", tint: P.regen) {
                Task { await exportVectorJSON() }
            }
            .disabled(!appState.isBLEConnected)
            if let vectorStatus {
                Text(vectorStatus).font(F.pill).foregroundStyle(P.textSecondary)
            }
        }
        .cockpitCard()
    }

    private var zeroStartCard: some View {
        VStack(alignment: .leading, spacing: S.sm) {
            Text("Kick-Start & TCS Check").font(F.reading)
            Text("Reads current kick-start speed (0x7F) and traction control (0xF3) without modifying controller state.")
                .font(F.pill).foregroundStyle(P.textSecondary)
            labButton("Check Kick-Start & TCS", tint: P.powerDrawAccent) {
                runZeroStartProbe()
            }
            .disabled(writeLocked || busy)
            if let zeroStartResult { statusText(zeroStartResult) }
        }
        .cockpitCard()
    }

    private var dangerZoneCard: some View {
        VStack(alignment: .leading, spacing: S.sm) {
            Text("Danger Zone").font(F.reading).foregroundStyle(P.critical)
            Text("Force Re-Pair is stationary-only and requires two-step confirmation before emitting SET_PWD.")
                .font(F.pill).foregroundStyle(P.textSecondary)
            labButton("Force Re-Pair (SET_PWD)", tint: P.critical) {
                showRepairStep1 = true
            }
            .disabled(writeLocked || busy || appState.controlBusy)
            if let repairStatus {
                Text(repairStatus).font(F.pill).foregroundStyle(P.textSecondary)
            }
        }
        .cockpitCard()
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

    private func labButton(_ title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(F.pill)
                .foregroundStyle(tint)
                .padding(.horizontal, S.md)
                .gloveTapTarget()
                .background(P.surface2, in: RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous))
        }
        .buttonStyle(.cockpitPress)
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
