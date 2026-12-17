import Foundation
import XCTest
@testable import E3Cockpit

final class ChargingGuardServiceTests: XCTestCase {
    private actor MockNotifier: ChargeNotificationScheduling {
        private(set) var notifiedSoCs: [Int] = []
        func scheduleTargetReached(socPercent: Int) async {
            notifiedSoCs.append(socPercent)
        }
    }

    private actor MockWebhook: ChargeWebhookSending {
        private(set) var triggeredURLs: [URL] = []
        var result = true
        func trigger(url: URL) async -> Bool {
            triggeredURLs.append(url)
            return result
        }
    }

    @MainActor
    func testETA80And100NotificationAndWebhookTrigger() async {
        let notifier = MockNotifier()
        let webhook = MockWebhook()
        let service = ChargingGuardService(notifier: notifier, webhookSender: webhook, usableCapacityWh: 340)

        let ride = CockpitRide()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var telemetry = ScooterTelemetry.unavailable(reason: "Init")
        telemetry.speedMPH = .measured(0, at: t0)
        telemetry.stateOfChargePercent = .measured(60, at: t0)
        telemetry.batteryVoltage = .measured(40.0, at: t0)
        ride.data.connected = true
        ride.data.telemetry = telemetry
        ride.data.charging = ParkedSnapshot.Charging(
            pluggedIn: .measured(true, at: t0),
            watts: .measured(68.0, at: t0),
            eighty: .unavailable(reason: "Init"),
            full: .unavailable(reason: "Init"),
            guardEnabled: true,
            tonight: nil
        )

        await service.evaluate(
            ride: ride,
            guardEnabled: true,
            alwaysOnEnabled: true,
            isSceneActive: true,
            webhookURLString: "https://example.com/shortcut",
            now: t0
        )

        // 20% of 340 Wh = 68 Wh at 68 W -> 1 hour to 80%, 2 hours to 100%
        XCTAssertEqual(service.eta80Daily.value?.timeIntervalSince(t0) ?? -1, 3_600, accuracy: 1)
        XCTAssertEqual(service.eta100Trip.value?.timeIntervalSince(t0) ?? -1, 7_200, accuracy: 1)
        XCTAssertTrue(service.isAlwaysOnActive)
        let firstNotifs = await notifier.notifiedSoCs
        let firstHooks = await webhook.triggeredURLs
        XCTAssertTrue(firstNotifs.isEmpty)
        XCTAssertTrue(firstHooks.isEmpty)

        // Reach 82% -> fires notification and webhook once.
        let t1 = t0.addingTimeInterval(3_700)
        ride.data.telemetry.stateOfChargePercent = .measured(82, at: t1)
        await service.evaluate(
            ride: ride,
            guardEnabled: true,
            alwaysOnEnabled: true,
            isSceneActive: true,
            webhookURLString: "https://example.com/shortcut",
            now: t1
        )

        let secondNotifs = await notifier.notifiedSoCs
        let secondHooks = await webhook.triggeredURLs
        XCTAssertEqual(secondNotifs, [82])
        XCTAssertEqual(secondHooks.count, 1)

        // Re-evaluating while still plugged in does not duplicate.
        await service.evaluate(
            ride: ride,
            guardEnabled: true,
            alwaysOnEnabled: true,
            isSceneActive: true,
            webhookURLString: "https://example.com/shortcut",
            now: t1.addingTimeInterval(10)
        )
        let thirdNotifs = await notifier.notifiedSoCs
        let thirdHooks = await webhook.triggeredURLs
        XCTAssertEqual(thirdNotifs, [82])
        XCTAssertEqual(thirdHooks.count, 1)
    }
}
