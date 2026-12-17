import Foundation
import Synchronization

enum AmbientWriteOutcome: Equatable, Sendable {
    case confirmed(AmbientEffect, at: Date)
    case skippedUnchanged
    case skippedCooldown(remainingSeconds: TimeInterval)
    case skippedDuplicate
    case blockedMovingOrStaleSpeed
    case blockedDisconnected
    case blockedMasterDisabled
    case writeFailed
    case readbackMismatch(observed: AmbientEffect?)
}

enum AmbientDispatchError: Error, Sendable {
    case movingOrStaleSpeed
    case masterDisabled
}

final class AmbientCooldownStore: Sendable {
    static let minimumSeconds: TimeInterval = 30
    private static let key = "e3.ambient.lastWriteAt"
    private let suiteName: String?
    private let lock = Mutex<Date?>(nil)

    init(suiteName: String? = nil) {
        self.suiteName = suiteName
        let defaults = Self.defaults(for: suiteName)
        if let stored = defaults.object(forKey: Self.key) as? Double {
            lock.withLock { $0 = Date(timeIntervalSince1970: stored) }
        }
    }

    func remaining(at now: Date = .now) -> TimeInterval {
        lock.withLock { last in
            let recorded = last ?? (Self.defaults(for: suiteName).object(forKey: Self.key) as? Double)
                .map { Date(timeIntervalSince1970: $0) }
            guard let recorded else { return 0 }
            let elapsed = now.timeIntervalSince(recorded)
            if elapsed < 0 { return Self.minimumSeconds }
            return max(0, Self.minimumSeconds - elapsed)
        }
    }

    func reserve(at now: Date = .now) {
        lock.withLock { last in
            last = now
            Self.defaults(for: suiteName).set(now.timeIntervalSince1970, forKey: Self.key)
        }
    }

    private static func defaults(for suiteName: String?) -> UserDefaults {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) { return suite }
        return .standard
    }
}

extension ScooterBLEActor {
    var hasFreshZeroSpeed: Bool {
        guard isRiding == false,
              case .measured(let stamp) = latest.speedMPH.provenance,
              let mph = latest.speedMPH.value, mph < ParkedSnapshot.stationaryDeadbandMPH,
              Date().timeIntervalSince(stamp) <= 2.5 else { return false }
        return true
    }

    func ambientCooldownRemaining(at now: Date = .now) -> TimeInterval {
        ambientCooldown.remaining(at: now)
    }

    func setDriveAmbientEffect(
        _ effect: AmbientEffect,
        readbackDelay: Duration = .milliseconds(350)
    ) async -> AmbientWriteOutcome {
        await setAmbientEffect(effect, for: .drive, isAutomatic: true, readbackDelay: readbackDelay)
    }

    func setAmbientEffect(
        _ effect: AmbientEffect,
        for mode: RideMode,
        isAutomatic: Bool = false,
        readbackDelay: Duration = .milliseconds(350)
    ) async -> AmbientWriteOutcome {
        guard let expectedSession = session, handshake.state == .ready else { return .blockedDisconnected }
        guard await ensureFreshZeroSpeed(expectedSession: expectedSession) else { return .blockedMovingOrStaleSpeed }
        guard latest.ambient.enabled.live == true else { return .blockedMasterDisabled }
        if latest.ambient.effect(for: mode).live == effect { return .skippedUnchanged }
        guard !hasPendingWriteNR else { return .skippedDuplicate }
        if isAutomatic {
            let remaining = ambientCooldown.remaining(at: Date())
            if remaining > 0 { return .skippedCooldown(remainingSeconds: remaining) }
        }

        let register: UInt8
        let key: RegisterKey<AmbientEffect>
        switch mode {
        case .eco: register = 0x8A; key = .ambientEco
        case .drive: register = 0x8B; key = .ambientDrive
        case .sport: register = 0x8C; key = .ambientSport
        }

        if isAutomatic { ambientCooldown.reserve(at: Date()) }
        let frame = Frame(
            source: ScooterBLEConstants.app,
            destination: ScooterBLEConstants.controller,
            opcode: .writeNR,
            index: register,
            payload: Data([UInt8(effect.rawValue), 0x00])
        )
        do {
            try await enqueueWriteNR(frame)
        } catch AmbientDispatchError.movingOrStaleSpeed {
            return .blockedMovingOrStaleSpeed
        } catch AmbientDispatchError.masterDisabled {
            return .blockedMasterDisabled
        } catch {
            return session == expectedSession ? .writeFailed : .blockedDisconnected
        }

        guard session == expectedSession, handshake.state == .ready else { return .blockedDisconnected }
        do { try await Task.sleep(for: readbackDelay) } catch { return .writeFailed }
        guard session == expectedSession, handshake.state == .ready else { return .blockedDisconnected }

        let readback = await read(key, session: expectedSession, fast: false)
        guard session == expectedSession else { return .blockedDisconnected }
        latest.ambient.setEffect(readback, for: mode)
        if readback.live == effect { return .confirmed(effect, at: Date()) }
        return .readbackMismatch(observed: readback.live)
    }
}
