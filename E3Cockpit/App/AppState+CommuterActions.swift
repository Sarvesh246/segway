import Foundation
import SwiftData

extension AppState {
    func saveCurrentParkingSpot(title: String? = nil) {
        let coordinate = ride.riderPosition ?? ride.stop?.rack.coordinate ?? ride.camera.value?.target
        guard let coordinate, coordinate.isValid else {
            emitCommandMessage("Waiting for location to save parking pin.", isError: true, feedback: .error)
            return
        }
        let resolvedTitle = title ?? ride.stop?.rack.title ?? "Parked E3 Pro"
        let card = ParkedCardItem(
            id: "park-\(UUID().uuidString)",
            title: resolvedTitle,
            coordinate: coordinate,
            source: .user,
            parkedAt: .measured(.now, at: .now),
            isLocked: ride.data.telemetry.isLocked,
            walkDuration: .unavailable(reason: "Walk estimate pending")
        )
        ride.data.parking = card
        ParkedCardStore.save(card, to: defaults)
        emitCommandMessage("Parking spot saved at \(resolvedTitle)", isError: false, feedback: .success)
    }

    func scheduleChargeTonightReminder(hour: Int = 21, minute: Int = 0) {
        var cal = Calendar.current
        cal.timeZone = .current
        let now = Date()
        var target = cal.date(bySettingHour: hour, minute: minute, second: 0, of: now) ?? now.addingTimeInterval(3_600)
        if target <= now {
            target = cal.date(byAdding: .day, value: 1, to: target) ?? now.addingTimeInterval(3_600)
        }
        let soc = ride.data.telemetry.stateOfChargePercent.value.map { "\(Int($0.rounded()))%" } ?? "low"
        Task {
            await DefaultLocalNotificationPoster.shared.schedule(
                id: "charge.tonight.\(Int(target.timeIntervalSince1970))",
                title: "Plug in your E3 Pro tonight",
                body: "Battery is at \(soc) — charge tonight so you’re ready for tomorrow’s rides.",
                at: target,
                category: .chargeReminder
            )
            emitCommandMessage("Charge reminder set for \(target.formatted(date: .omitted, time: .shortened))", isError: false, feedback: .success)
        }
    }

    /// Stationary-guarded light flash for BLE "Find My Scooter" Radar mode.
    /// Uses tail-light toggle (and respects the 30s flash cooldown to prevent flash wear).
    func flashFinderLights() async {
        guard isBLEConnected, ride.data.stopped else {
            emitCommandMessage("Connect and keep scooter stationary to flash lights.", isError: true, feedback: .error)
            return
        }
        guard ride.radar.flashCooldownRemaining == 0 else {
            emitCommandMessage("Wait \(ride.radar.flashCooldownRemaining)s before flashing again.", isError: true, feedback: .error)
            return
        }
        ride.radar.markLightsFlashed()
        let original = ride.data.telemetry.tailLightMode.live ?? .alwaysOn
        let toggled: TailLightMode = (original == .alwaysOn) ? .flashing : .alwaysOn
        _ = await exclusive(busy: .skippedDuplicate) { await self.setTailLightMode(toggled) }
        try? await Task.sleep(for: .seconds(2))
        _ = await exclusive(busy: .skippedDuplicate) { await self.setTailLightMode(original) }
        emitCommandMessage("Flashed rear lights", isError: false, feedback: .success)
    }

    func refreshCommuteWeatherAdvice() async {
        let coord = ride.riderPosition ?? ride.camera.value?.target ?? GeoCoordinate(latitude: 30.6151563, longitude: -96.3428973)
        let client = WeatherContextClient(googleAPIKey: MapsConfiguration.key ?? "", quotaGate: .shared)
        if let window = try? await client.weather(at: coord) {
            ride.weatherWindow = window
        }
        ride.weatherAdvice = CommuteWeatherAdvisor.evaluate(
            window: ride.weatherWindow,
            nextDeparture: ride.data.departure?.plan.departure.value,
            coordinate: coord,
            isHeadlightOn: ride.data.telemetry.isHeadlightOn.live,
            isStationary: ride.data.stopped
        )
    }
}
