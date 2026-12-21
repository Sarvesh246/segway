import Foundation
import Observation

/// Watches a locked scooter for unexpected motion or unexpected BLE tether loss.
@MainActor
@Observable
final class AntiTheftWatchService {
    struct AlertEvent: Equatable, Sendable {
        enum Kind: String, Sendable {
            case lockedMotion = "Locked Scooter Moved"
            case tetherDropped = "BLE Tether Lost"
        }

        let kind: Kind
        let message: String
        let triggeredAt: Date
    }

    static let motionWatchKey = "security.motionWatch.enabled"
    static let tetherAlarmKey = "security.tetherAlarm.enabled"
    static let alertCooldownSeconds: TimeInterval = 45

    private let defaults: UserDefaults
    private let notifier: any LocalNotificationPosting
    private var lastAlertAt: Date?

    var isMotionWatchEnabled: Bool {
        didSet { defaults.set(isMotionWatchEnabled, forKey: Self.motionWatchKey) }
    }
    var isTetherAlarmEnabled: Bool {
        didSet { defaults.set(isTetherAlarmEnabled, forKey: Self.tetherAlarmKey) }
    }

    private(set) var activeAlert: AlertEvent?
    private(set) var armedWhileLocked = false

    init(
        defaults: UserDefaults = .standard,
        notifier: any LocalNotificationPosting = DefaultLocalNotificationPoster.shared
    ) {
        self.defaults = defaults
        self.notifier = notifier
        self.isMotionWatchEnabled = defaults.object(forKey: Self.motionWatchKey) as? Bool ?? true
        self.isTetherAlarmEnabled = defaults.object(forKey: Self.tetherAlarmKey) as? Bool ?? false
    }

    func evaluateTelemetry(_ telemetry: ScooterTelemetry, now: Date = .now) -> AlertEvent? {
        let locked = telemetry.isLocked.live == true
        armedWhileLocked = locked
        guard locked, isMotionWatchEnabled else { return nil }
        let speed = telemetry.speedMPH.live ?? 0
        guard speed >= 0.8 else { return nil }
        return trigger(
            kind: .lockedMotion,
            message: "Locked scooter detected moving (\(String(format: "%.1f", speed)) mph).",
            now: now
        )
    }

    func handleUnexpectedDisconnect(wasLocked: Bool, wasExpectedPowerOff: Bool, now: Date = .now) -> AlertEvent? {
        guard wasLocked, !wasExpectedPowerOff, isTetherAlarmEnabled else { return nil }
        return trigger(
            kind: .tetherDropped,
            message: "Bluetooth tether to your locked E3 Pro dropped unexpectedly.",
            now: now
        )
    }

    func dismissAlert() {
        activeAlert = nil
    }

    private func trigger(kind: AlertEvent.Kind, message: String, now: Date) -> AlertEvent? {
        if let lastAlertAt, now.timeIntervalSince(lastAlertAt) < Self.alertCooldownSeconds {
            return nil
        }
        lastAlertAt = now
        let event = AlertEvent(kind: kind, message: message, triggeredAt: now)
        activeAlert = event
        Task {
            await notifier.postImmediate(
                id: "security.\(kind.rawValue).\(Int(now.timeIntervalSince1970))",
                title: kind.rawValue,
                body: message,
                category: .security,
                criticalSound: true
            )
        }
        return event
    }
}
