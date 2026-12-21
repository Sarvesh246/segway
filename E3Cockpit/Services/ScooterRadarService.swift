import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// Hot/cold BLE RSSI proximity radar ("Geiger-Counter Mode") for locating a parked E3 Pro.
@MainActor
@Observable
final class ScooterRadarService {
    enum Band: String, Equatable, Sendable {
        case searching = "Searching"
        case cold = "Far"
        case warm = "Getting closer"
        case hot = "Very close"
        case rightHere = "Right here"
    }

    private(set) var isActive = false
    private(set) var smoothedRSSI: Double?
    private(set) var normalizedStrength: Double = 0
    private(set) var band: Band = .searching
    private(set) var lastFlashAt: Date?

    private var tickTask: Task<Void, Never>?
    private var rssiProvider: (() -> Double?)?

    static let flashCooldownSeconds: TimeInterval = 30

    var flashCooldownRemaining: Int {
        guard let lastFlashAt else { return 0 }
        return max(0, Int(ceil(Self.flashCooldownSeconds - Date().timeIntervalSince(lastFlashAt))))
    }

    func start(rssiProvider: @escaping () -> Double?) {
        self.rssiProvider = rssiProvider
        isActive = true
        update(rssi: rssiProvider())
        restartTickLoop()
    }

    func stop() {
        isActive = false
        tickTask?.cancel()
        tickTask = nil
        rssiProvider = nil
    }

    func update(rssi: Double?) {
        smoothedRSSI = rssi
        let metrics = Self.classify(rssi: rssi)
        normalizedStrength = metrics.strength
        band = metrics.band
    }

    func markLightsFlashed(at date: Date = .now) {
        lastFlashAt = date
    }

    static func classify(rssi: Double?) -> (strength: Double, band: Band, intervalSeconds: TimeInterval) {
        guard let rssi, rssi.isFinite else {
            return (0, .searching, 1.4)
        }
        // Typical BLE RSSI range: -95 dBm (far) to -45 dBm (within ~1m).
        let clamped = min(-42.0, max(-95.0, rssi))
        let strength = (clamped - (-95.0)) / (-42.0 - (-95.0))
        let band: Band
        let interval: TimeInterval
        switch rssi {
        case (-55)...:
            band = .rightHere
            interval = 0.18
        case (-67)..<(-55):
            band = .hot
            interval = 0.34
        case (-79)..<(-67):
            band = .warm
            interval = 0.62
        default:
            band = .cold
            interval = 1.05
        }
        return (strength, band, interval)
    }

    private func restartTickLoop() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.isActive {
                let current = self.rssiProvider?()
                self.update(rssi: current)
                let metrics = Self.classify(rssi: current)
                if current != nil {
                    self.emitGeigerTick(strength: metrics.strength)
                }
                let ms = Int(metrics.intervalSeconds * 1000)
                try? await Task.sleep(for: .milliseconds(max(140, ms)))
            }
        }
    }

    private func emitGeigerTick(strength: Double) {
        #if canImport(UIKit)
        let style: UIImpactFeedbackGenerator.FeedbackStyle = strength >= 0.75 ? .heavy : (strength >= 0.45 ? .medium : .light)
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.impactOccurred(intensity: CGFloat(max(0.35, min(1.0, strength))))
        #endif
    }
}
