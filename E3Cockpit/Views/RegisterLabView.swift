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
    @State private var zeroStartResult: ProvenancedValue<String>?
    @State private var showImportSheet = false
    @State private var showRepairStep1 = false
    @State private var showRepairStep2 = false
    @State private var repairWarningToken: UUID?
    @State private var repairStatus: String?

    private var writeLocked: Bool { appState.isWriteLocked }

    private var diffRows: [RegisterDiffRow] {
        guard let a = snapshotA, let b = snapshotB else { return [] }
        let keys = Set(a.registers.keys).union(b.registers.keys).sorted()
        return keys.map { addr in
            RegisterDiffRow(address: addr, before: a.registers[addr] ?? Data(), after: b.registers[addr] ?? Data())
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: S.lg) {
                    if appState.ride.data.moving {
                        Label("Stationary Write-Lock Active (≥ 0.8 mph)", systemImage: "lock.shield")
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
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .modifier(ScooterPicker(appState: appState, inLab: true))
            .sheet(isPresented: $showImportSheet) {
                CredentialImportSheet { _ in
                    showImportSheet = false
                    Task { await appState.connectBLE() }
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
                    .disabled(!appState.isBLEConnected)
                labButton("Capture B", tint: P.powerDrawAccent) { captureSnapshot(slot: "B") }
                    .disabled(!appState.isBLEConnected)
            }
            if let snapshotStatus {
                TelemetryReadout(reading: snapshotStatus, font: F.detail) { Text($0) }
            }
            if !diffRows.isEmpty {
                VStack(alignment: .leading, spacing: S.xs) {
                    ForEach(diffRows) { row in
                        HStack(spacing: S.sm) {
                            Text(String(format: "0x%02X", row.address)).foregroundStyle(P.textSecondary)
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
        .cockpitCard()
    }

    private var zeroStartCard: some View {
        VStack(alignment: .leading, spacing: S.sm) {
            Text("Elevated-Wheel Zero-Start Probe").font(F.reading)
            Text("Writes 0x00 and immediately reads back to detect native Zero-Start vs. firmware clamp.")
                .font(F.pill).foregroundStyle(P.textSecondary)
            labButton("Run Zero-Start Probe (0x00)", tint: P.powerDrawAccent) {
                runZeroStartProbe()
            }
            .disabled(writeLocked)
            if let zeroStartResult {
                TelemetryReadout(reading: zeroStartResult, font: F.detail) { Text($0) }
            }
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
            .disabled(writeLocked)
            if let repairStatus {
                Text(repairStatus).font(F.pill).foregroundStyle(P.textSecondary)
            }
        }
        .cockpitCard()
    }

    private func metric<V: Sendable>(_ label: String, _ reading: ProvenancedValue<V>, format: @escaping (V) -> Text) -> some View {
        VStack(alignment: .leading, spacing: S.xs) {
            Text(label).font(F.pill).foregroundStyle(P.textSecondary)
            TelemetryReadout(reading: reading.displayed(connected: appState.isBLEConnected), font: F.detail, format: format)
        }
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
        .buttonStyle(.plain)
    }

    private func captureSnapshot(slot: String) {
        if appState.isBLEConnected { snapshotStatus = .unavailable(reason: "Snapshot \(slot) pending Phase 0 register reads") }
    }

    private func runZeroStartProbe() {
        if !writeLocked { zeroStartResult = .unavailable(reason: "Zero-Start probe pending Phase 0 verification") }
    }

    private func prepareRepairStep2() {
        let unavailable = "Repair unavailable: connect to scooter and ensure stationary state."
        guard !writeLocked else { repairStatus = unavailable; return }
        Task {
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
        defer { repairWarningToken = nil }
        do {
            let approval = try await actor.confirmRepair(warning: token)
            var bytes = [UInt8](repeating: 0, count: 16)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
                repairStatus = "Force Re-Pair aborted: secure random generation failed."
                return
            }
            let replacement = Data(bytes)
            let newPairing = try await actor.forceRepair(approval, replacement: replacement, forceRepairConfirmation: true)
            try KeychainCredentialStore.shared.setData(newPairing.password ?? replacement, for: .blePwd)
            repairStatus = "Force Re-Pair succeeded and new pwd saved to Keychain."
        } catch {
            repairStatus = "Force Re-Pair aborted: \(error)"
        }
    }

    private func hex(_ data: Data) -> String { data.isEmpty ? "—" : data.map { String(format: "%02X", $0) }.joined(separator: " ") }
}
