import Foundation

struct ClockSyncReport: Equatable, Sendable {
    let bleSynced: Bool
    let bmsSynced: Bool
    let syncedAt: Date
}

extension ScooterBLEActor {
    static let clockSyncIntervalSeconds: TimeInterval = 6 * 3_600
    static let clockSyncKey = "ble.lastClockSyncAt"

    /// Quietly syncs Unix time to BLE (0x21:0x26 wUnixTime) and BMS (0x07:0x10 wSysTime)
    /// when parked so internal logs and BMS timestamps stay accurate without the official app.
    func syncScooterClocksIfNeeded(
        now: Date = .now,
        force: Bool = false,
        defaults: UserDefaults = .standard
    ) async -> ClockSyncReport? {
        guard let expectedSession = session, handshake.state == .ready, !isPollingPaused else { return nil }
        guard isRiding != true else { return nil }
        let standby = latest.isScooterAwake.live == false
        if !standby, latest.speedMPH.live != 0 {
            return nil
        }
        if !force, let last = defaults.object(forKey: Self.clockSyncKey) as? Date,
           abs(now.timeIntervalSince(last)) < Self.clockSyncIntervalSeconds {
            return nil
        }

        // Claim the sync window immediately so rapid telemetry frames don't queue duplicate writes.
        defaults.set(now, forKey: Self.clockSyncKey)

        let unix = UInt32(max(0, min(Double(UInt32.max), now.timeIntervalSince1970.rounded())))
        let payload = Self.littleEndianBytes(unix)

        var bleOK = false
        let bleFrame = Frame(
            source: ScooterBLEConstants.app,
            destination: ScooterBLEConstants.ble,
            opcode: .writeNR,
            index: 0x26,
            payload: payload
        )
        do {
            try await enqueueWriteNR(bleFrame)
            bleOK = true
        } catch {
            bleOK = false
        }

        var bmsOK = false
        if !standby, session == expectedSession {
            let bmsFrame = Frame(
                source: ScooterBLEConstants.app,
                destination: ScooterBLEConstants.bms,
                opcode: .bmsSysTime,
                index: 0x10,
                payload: payload
            )
            do {
                try await enqueueWriteNR(bmsFrame)
                bmsOK = true
            } catch {
                bmsOK = false
            }
        }

        if bleOK || bmsOK {
            let label = (bleOK && bmsOK) ? "BLE + BMS clock synced" : (bleOK ? "BLE clock synced" : "BMS clock synced")
            BLEDiagnosticStore.shared.update {
                $0.lastCommandCategory = "ClockSync"
                $0.lastCommandOutcome = label
            }
            return ClockSyncReport(bleSynced: bleOK, bmsSynced: bmsOK, syncedAt: now)
        }
        return nil
    }

    static func littleEndianBytes(_ value: UInt32) -> Data {
        Data([
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF)
        ])
    }
}
