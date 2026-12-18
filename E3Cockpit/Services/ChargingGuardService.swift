import Foundation
import Observation
import UserNotifications

protocol ChargeNotificationScheduling: Sendable {
    func scheduleTargetReached(socPercent: Int) async
}

protocol ChargeWebhookSending: Sendable {
    func trigger(url: URL) async -> Bool
}

struct DefaultChargeNotificationScheduler: ChargeNotificationScheduling {
    func scheduleTargetReached(socPercent: Int) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let authorized: Bool
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            authorized = true
        case .notDetermined:
            authorized = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        default:
            authorized = false
        }
        guard authorized else { return }

        let content = UNMutableNotificationContent()
        content.title = "E3 Pro Charge Target Reached"
        content.body = "Battery is at \(socPercent)%. Unplug or turn off the smart plug."
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "e3cockpit.charge.target80",
            content: content,
            trigger: nil
        )
        try? await center.add(request)
    }
}

private final class WebhookNoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct DefaultChargeWebhookSender: ChargeWebhookSending {
    func trigger(url: URL) async -> Bool {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        let session = URLSession(
            configuration: .ephemeral,
            delegate: WebhookNoRedirectDelegate(),
            delegateQueue: nil
        )
        defer { session.finishTasksAndInvalidate() }
        do {
            let (_, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            return (200..<300).contains(code)
        } catch {
            return false
        }
    }
}

@MainActor
@Observable
final class ChargingGuardService {
    private let notifier: any ChargeNotificationScheduling
    private let webhookSender: any ChargeWebhookSending
    private let usableCapacityWh: Double

    private(set) var eta80Daily: ProvenancedValue<Date> = .unavailable(reason: "Not charging")
    private(set) var eta100Trip: ProvenancedValue<Date> = .unavailable(reason: "Not charging")
    private(set) var notificationSentThisSession = false
    private(set) var webhookSentThisSession = false
    private(set) var isAlwaysOnActive = false

    /// A brief BLE blip isn't an unplug.
    private static let unplugConfirmSeconds: TimeInterval = 60
    private static let maximumWebhookAttempts = 3
    private static let webhookRetrySeconds: TimeInterval = 60
    @ObservationIgnored private var unpluggedSince: Date?
    @ObservationIgnored private var webhookAttempts = 0
    @ObservationIgnored private var nextWebhookAttempt = Date.distantPast
    @ObservationIgnored private var webhookInFlight = false

    static func requestNotificationPermission() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    private func resetSessionFlags() {
        notificationSentThisSession = false
        webhookSentThisSession = false
        webhookAttempts = 0
        nextWebhookAttempt = .distantPast
    }

    init(
        notifier: any ChargeNotificationScheduling = DefaultChargeNotificationScheduler(),
        webhookSender: any ChargeWebhookSending = DefaultChargeWebhookSender(),
        usableCapacityWh: Double = 340.0
    ) {
        self.notifier = notifier
        self.webhookSender = webhookSender
        self.usableCapacityWh = max(1, usableCapacityWh)
    }

    static func isValidWebhookURL(_ string: String) -> Bool {
        guard let url = URL(string: string, encodingInvalidCharacters: false) else { return false }
        return url.scheme?.lowercased() == "https"
            && url.host?.isEmpty == false
            && url.user == nil
            && url.password == nil
            && url.fragment == nil
    }

    func evaluate(
        ride: CockpitRide,
        guardEnabled: Bool,
        alwaysOnEnabled: Bool,
        isSceneActive: Bool,
        webhookURLString: String?,
        now: Date = .now
    ) async {
        let data = ride.data
        let pluggedIn = data.connected && data.charging?.pluggedIn.live == true
        if pluggedIn {
            if let since = unpluggedSince, now.timeIntervalSince(since) >= Self.unplugConfirmSeconds {
                resetSessionFlags()
            }
            unpluggedSince = nil
        } else {
            let since = unpluggedSince ?? now
            unpluggedSince = since
            if now.timeIntervalSince(since) >= Self.unplugConfirmSeconds { resetSessionFlags() }
        }
        guard pluggedIn, data.stopped else {
            eta80Daily = .unavailable(reason: data.connected ? "Not charging" : "BLE offline")
            eta100Trip = .unavailable(reason: data.connected ? "Not charging" : "BLE offline")
            isAlwaysOnActive = false
            return
        }

        isAlwaysOnActive = isSceneActive && alwaysOnEnabled
        let liveSoC = data.telemetry.stateOfChargePercent.live.flatMap { (0...100).contains($0) ? $0 : nil }
        let chargeWatts = chargingWatts(from: data)

        eta80Daily = computeETA(targetPercent: 80, currentSoC: liveSoC, chargeWatts: chargeWatts.live, now: now)
        eta100Trip = computeETA(targetPercent: 100, currentSoC: liveSoC, chargeWatts: chargeWatts.live, now: now)

        ride.data.charging?.eighty = eta80Daily
        ride.data.charging?.full = eta100Trip
        ride.data.charging?.guardEnabled = guardEnabled

        guard let soc = liveSoC else { return }

        if soc >= 80.0, !notificationSentThisSession {
            notificationSentThisSession = true
            await notifier.scheduleTargetReached(socPercent: Int(soc.rounded()))
        }

        if guardEnabled, isSceneActive, soc >= 80.0, !webhookSentThisSession, !webhookInFlight,
           webhookAttempts < Self.maximumWebhookAttempts, now >= nextWebhookAttempt,
           !Task.isCancelled, ride.data.stopped, ride.data.activeCharge != nil,
           ride.data.telemetry.stateOfChargePercent.live == soc {
            guard let webhookURLString, Self.isValidWebhookURL(webhookURLString),
                  let url = URL(string: webhookURLString) else {
                ride.webhookStatus = "Webhook unavailable. Check the saved URL."
                return
            }
            webhookInFlight = true
            webhookAttempts += 1
            nextWebhookAttempt = now.addingTimeInterval(Self.webhookRetrySeconds)
            ride.webhookStatus = "Sending charge request…"
            let ok = await webhookSender.trigger(url: url)
            webhookInFlight = false
            webhookSentThisSession = ok
            ride.webhookStatus = ok
                ? "Last webhook accepted. Check the plug to confirm charging stopped."
                : "Last webhook failed. Check the plug manually."
        }
    }

    private func chargingWatts(from data: ParkedSnapshot) -> ProvenancedValue<Double> {
        if let watts = data.charging?.watts.live, watts > 1 {
            return data.charging?.watts ?? .unavailable(reason: "No charge watts")
        }
        if let v = data.telemetry.batteryVoltage.live,
           let a = data.telemetry.batteryCurrentAmps.live,
           abs(v * a) > 1 {
            return .measured(abs(v * a), at: .now)
        }
        return .unavailable(reason: "Charging power unavailable")
    }

    private func computeETA(
        targetPercent: Double,
        currentSoC: Double?,
        chargeWatts: Double?,
        now: Date
    ) -> ProvenancedValue<Date> {
        guard let currentSoC else {
            return .unavailable(reason: "Live BMS SoC unavailable")
        }
        if currentSoC >= targetPercent {
            return .measured(now, at: now)
        }
        guard let chargeWatts, chargeWatts > 1, chargeWatts.isFinite else {
            return .unavailable(reason: "Charging rate unavailable")
        }
        let remainingWh = ((targetPercent - currentSoC) / 100.0) * usableCapacityWh
        guard let seconds = ChargeWindowCalculator.seconds(energyWh: remainingWh, netWatts: chargeWatts) else {
            return .unavailable(reason: "Charge duration unavailable")
        }
        return .estimated(now.addingTimeInterval(seconds), confidence: 0.75, sampleCount: 1)
    }
}
