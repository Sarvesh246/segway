import Foundation
import Observation
#if canImport(CoreMotion)
import CoreMotion
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Samples CoreMotion accelerometer data during rides for:
/// 1. Road-roughness / pothole scoring per segment.
/// 2. Fall / Hard-Impact Check-In (high-G impact + speed drop to 0 mph + 15s stillness -> 30s countdown -> emergency webhook).
@MainActor
@Observable
final class RideMotionMonitor {
    enum ImpactPhase: Equatable, Sendable {
        case idle
        case observingStillness(impactAt: Date)
        case checkInCountdown(secondsRemaining: Int)
        case alertSent(sentAt: Date)
    }

    static let impactCheckInEnabledKey = "safety.impactCheckIn.enabled"
    static let emergencyWebhookKey = "safety.emergency.webhookURL"
    static let impactGThreshold: Double = 3.2
    static let stillnessRequiredSeconds: TimeInterval = 15
    static let countdownDurationSeconds: Int = 30

    private let defaults: UserDefaults
    private let notifier: any LocalNotificationPosting
    private let session: URLSession
    #if canImport(CoreMotion)
    private let motionManager = CMMotionManager()
    #endif

    private var windowPeakG: Double = 0
    private var windowSamples: Int = 0
    private var windowExcessSum: Double = 0
    private var lastMotionSpikeAt: Date = .distantPast
    private var lastSpeedMPH: Double = 0
    private var lastCoordinate: GeoCoordinate?
    private var countdownTask: Task<Void, Never>?

    private(set) var isMonitoring = false
    private(set) var liveRoughnessScore: Double = 0
    private(set) var impactPhase: ImpactPhase = .idle

    var isImpactCheckInEnabled: Bool {
        didSet { defaults.set(isImpactCheckInEnabled, forKey: Self.impactCheckInEnabledKey) }
    }

    var emergencyWebhookURL: String {
        didSet { defaults.set(emergencyWebhookURL, forKey: Self.emergencyWebhookKey) }
    }

    init(
        defaults: UserDefaults = .standard,
        notifier: any LocalNotificationPosting = DefaultLocalNotificationPoster.shared,
        session: URLSession = .shared
    ) {
        self.defaults = defaults
        self.notifier = notifier
        self.session = session
        self.isImpactCheckInEnabled = defaults.object(forKey: Self.impactCheckInEnabledKey) as? Bool ?? true
        self.emergencyWebhookURL = defaults.string(forKey: Self.emergencyWebhookKey) ?? ""
    }

    func start() {
        guard !isMonitoring else { return }
        isMonitoring = true
        resetRoughnessWindow()
        #if canImport(CoreMotion)
        guard motionManager.isAccelerometerAvailable else { return }
        motionManager.accelerometerUpdateInterval = 0.05 // 20 Hz
        motionManager.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
            guard let self, let a = data?.acceleration else { return }
            let gMag = sqrt(a.x * a.x + a.y * a.y + a.z * a.z)
            self.ingestAccelerationG(gMag, now: .now)
        }
        #endif
    }

    func stop() {
        isMonitoring = false
        #if canImport(CoreMotion)
        motionManager.stopAccelerometerUpdates()
        #endif
        cancelCheckIn()
    }

    func updateRideState(speedMPH: Double?, coordinate: GeoCoordinate?, now: Date = .now) {
        if let coordinate, coordinate.isValid { lastCoordinate = coordinate }
        let currentSpeed = speedMPH ?? lastSpeedMPH
        defer { lastSpeedMPH = currentSpeed }

        if case .observingStillness(let impactAt) = impactPhase {
            if currentSpeed >= 2.0 {
                impactPhase = .idle
                return
            }
            let stillDuration = now.timeIntervalSince(max(impactAt, lastMotionSpikeAt))
            if currentSpeed <= 0.5, stillDuration >= Self.stillnessRequiredSeconds {
                beginCheckInCountdown()
            }
        }
    }

    /// Consumes and resets the accumulated segment roughness score in [0, 1].
    func consumeSegmentRoughness() -> Double? {
        guard windowSamples >= 5 else {
            resetRoughnessWindow()
            return nil
        }
        let avgExcess = windowExcessSum / Double(windowSamples)
        let peakFactor = min(1.0, max(0, (windowPeakG - 1.2) / 1.8))
        let score = min(1.0, max(0.0, avgExcess * 1.4 + peakFactor * 0.45))
        liveRoughnessScore = score
        resetRoughnessWindow()
        return score
    }

    func ingestAccelerationG(_ gMag: Double, now: Date = .now) {
        let excess = abs(gMag - 1.0)
        windowSamples += 1
        windowExcessSum += excess
        if gMag > windowPeakG { windowPeakG = gMag }

        // Smooth live roughness indicator for Cockpit HUD
        let instant = min(1.0, max(0.0, (excess - 0.15) / 1.2))
        liveRoughnessScore = liveRoughnessScore * 0.85 + instant * 0.15

        guard isImpactCheckInEnabled else { return }
        if excess > 0.45 { lastMotionSpikeAt = now }

        if case .idle = impactPhase, gMag >= Self.impactGThreshold, lastSpeedMPH >= 5.0 {
            impactPhase = .observingStillness(impactAt: now)
        } else if case .observingStillness = impactPhase, excess > 0.65 {
            // Rider is actively moving the phone/scooter; push stillness clock forward.
            lastMotionSpikeAt = now
        }
    }

    func cancelCheckIn() {
        countdownTask?.cancel()
        countdownTask = nil
        impactPhase = .idle
    }

    private func beginCheckInCountdown() {
        guard countdownTask == nil else { return }
        impactPhase = .checkInCountdown(secondsRemaining: Self.countdownDurationSeconds)
        Task {
            await notifier.postImmediate(
                id: "safety.impact.checkin",
                title: "Hard Impact Detected — Are You OK?",
                body: "Cancel within \(Self.countdownDurationSeconds)s or your emergency contact will be notified.",
                category: .safety,
                criticalSound: true
            )
        }
        countdownTask = Task { [weak self] in
            guard let self else { return }
            for remaining in stride(from: Self.countdownDurationSeconds, through: 1, by: -1) {
                if Task.isCancelled { return }
                self.impactPhase = .checkInCountdown(secondsRemaining: remaining)
                #if canImport(UIKit)
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                #endif
                try? await Task.sleep(for: .seconds(1))
            }
            if !Task.isCancelled {
                await self.dispatchEmergencyWebhook()
            }
        }
    }

    func dispatchEmergencyWebhook(now: Date = .now) async {
        impactPhase = .alertSent(sentAt: now)
        countdownTask = nil
        let trimmed = emergencyWebhookURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme?.lowercased() == "https" else { return }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload: [String: Any] = [
            "event": "fall_impact_unanswered",
            "timestamp": ISO8601DateFormatter().string(from: now),
            "app": "Segway +"
        ]
        if let coord = lastCoordinate, coord.isValid {
            payload["latitude"] = coord.latitude
            payload["longitude"] = coord.longitude
            payload["maps_url"] = "https://maps.google.com/?q=\(coord.latitude),\(coord.longitude)"
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        _ = try? await session.data(for: req)
    }

    private func resetRoughnessWindow() {
        windowPeakG = 0
        windowSamples = 0
        windowExcessSum = 0
    }
}
