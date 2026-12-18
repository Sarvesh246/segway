import Foundation
#if canImport(CoreBluetooth)
import CoreBluetooth
#endif

extension ScooterBLEConnectionManager {
    var isExpectingPowerOff: Bool { (expectedPowerOffUntil ?? .distantPast) > Date() }

    func expectPowerOff() { expectedPowerOffUntil = Date().addingTimeInterval(20) }

    func cancelAutoReconnect() { reconnectTask?.cancel(); reconnectTask = nil }

    /// Stops the session monitor so a deliberate disconnect isn't reported or retried.
    func stopSessionMonitor() {
        cancelAutoReconnect()
        monitorTask?.cancel()
        monitorTask = nil
    }

    func shouldRecover(_ appState: AppState) -> Bool {
        autoConnectEnabled && !appState.isReleasePaused && !isExpectingPowerOff
    }

    func takePendingRestoredDevice() -> UUID? {
        defer { pendingRestoredDevice = nil }
        return pendingRestoredDevice
    }

    /// Waits for an in-progress connect so callers like `segwayplus://wake` aren't silently dropped.
    func waitForConnectAttempt() async {
        for _ in 0..<150 where isConnecting {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
    }

    #if canImport(CoreBluetooth)
    func didConnect(to target: DiscoveredScooter, appState: AppState) async {
        let credentials = KeychainCredentialStore.shared
        try? credentials.setPeripheralUUID(target.id)
        if let name = target.name { try? credentials.setString(name, for: .bleName) }
        connectionPhase = .synchronizing
        expectedPowerOffUntil = nil
        appState.markBLEConnected()
        if isInBackground && !appState.isBackgroundRideActive {
            isPollingPaused = true
            bgLink.pauseRSSIPoll()
            await actor.pauseForBackground()
        } else {
            isPollingPaused = false
            startSessionMonitor(appState: appState)
        }
    }

    /// An interrupted Force Re-Pair may leave the scooter holding the staged password.
    func recoverStagedPairing(_ pairing: Pairing, target: DiscoveredScooter, appState: AppState) async -> Bool {
        let credentials = KeychainCredentialStore.shared
        guard !Task.isCancelled,
              let staged = try? credentials.data(for: .blePwdPending), staged.count == 16,
              staged != pairing.password else { return false }
        do {
            let candidate = Pairing(name: pairing.name, serial: pairing.serial, password: staged)
            try await actor.connect(device: target.id, pairing: candidate)
            try credentials.updatePassword(staged)
            try? credentials.delete(.blePwdPending)
        } catch {
            return false
        }
        await didConnect(to: target, appState: appState)
        return true
    }

    /// Runs the password replacement with the monitor stopped, so recovery can't tear down the repaired session.
    /// The caller has already staged `replacement` and collected both confirmations.
    func forceRepair(_ approval: RepairApproval, replacement: Data, appState: AppState) async throws {
        guard !isConnecting else { throw BLEError.busy }
        stopSessionMonitor()
        isConnecting = true
        appState.controlBusy = true
        defer {
            isConnecting = false
            appState.controlBusy = false
        }
        do {
            _ = try await actor.forceRepair(
                approval, replacement: replacement, forceRepairConfirmation: true,
                onPasswordAccepted: { try? KeychainCredentialStore.shared.updatePassword(replacement) }
            )
        } catch {
            appState.handleBLEDisconnected(reason: "Re-pair didn’t finish. Tap Connect to recover.")
            throw error
        }
        try KeychainCredentialStore.shared.updatePassword(replacement)
        try? KeychainCredentialStore.shared.delete(.blePwdPending)
        appState.markBLEConnected()
        startSessionMonitor(appState: appState)
    }
    #endif

    func startSessionMonitor(appState: AppState) {
        #if canImport(CoreBluetooth)
        monitorTask?.cancel()
        monitorTask = Task { [weak self, weak appState] in
            while !Task.isCancelled {
                guard let self, let appState else { return }
                let (session, tx, rx, sample, rtt) = await actor.snapshot()
                guard !Task.isCancelled else { return }
                if session == nil {
                    if appState.isBLEConnected { handleLostSession(appState: appState) }
                    return
                }
                guard appState.isBLEConnected else { return }
                let diag = BLEDiagnosticStore.shared.snapshot()
                connectionPhase = sample.isScooterAwake.live == nil ? .synchronizing : (diag.phase == .degraded ? .degraded : .healthy)
                if sample != appState.ride.data.telemetry {
                    appState.applyLiveTelemetry(sample, tx: tx, rx: rx, rttMs: rtt)
                    if let serial = activeSerial { VehicleStateCache.save(sample, serial: serial) }
                } else if tx != appState.txCounter.live || rx != appState.rxCounter.live {
                    appState.updateBLECounters(tx: tx, rx: rx)
                }
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            }
        }
        #endif
    }

    private func handleLostSession(appState: AppState) {
        let willRecover = shouldRecover(appState)
        connectionPhase = willRecover ? .reconnecting : .disconnected
        appState.handleBLEDisconnected(reason: disconnectReason(willRecover: willRecover))
        guard willRecover else { return }
        if isInBackground, !appState.isBackgroundRideActive, let deviceID = activeDeviceID {
            bgLink.queuePendingBackgroundConnect(device: deviceID)
        } else {
            scheduleAutoReconnect(appState: appState)
        }
    }

    func disconnectReason(willRecover: Bool) -> String? {
        if willRecover { return nil }
        return isExpectingPowerOff ? "Scooter powered off." : "Scooter connection closed."
    }

    func scheduleAutoReconnect(appState: AppState) {
        #if canImport(CoreBluetooth)
        guard shouldRecover(appState) else { return }
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self, weak appState] in
            let schedule = [2, 4, 8, 15, 25, 30] + Array(repeating: 45, count: 12)
            for (idx, base) in schedule.enumerated() {
                let jitter = Double.random(in: 0...0.8)
                try? await Task.sleep(for: .seconds(Double(base) + jitter))
                guard let self, let appState, !Task.isCancelled,
                      shouldRecover(appState), !appState.isBLEConnected else { return }
                // Another attempt is running; try again on the next slot instead of giving up.
                if isConnecting { continue }
                connectionPhase = idx >= 3 ? .outOfRange : .reconnecting
                BLEDiagnosticStore.shared.update { $0.reconnectCount += 1; $0.phase = connectionPhase }
                await connect(appState: appState, silentIfUnpaired: true, retrying: true)
                if appState.isBLEConnected { return }
            }
        }
        #endif
    }
}
