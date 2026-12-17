#if DEBUG
import SwiftData
import SwiftUI

@MainActor
private struct DrawerPreview: View {
    let battery: Bool
    let ride = CockpitRide()
    let store: ModelContainer

    init(battery: Bool) {
        self.battery = battery
        let schema = Schema([IntelligenceProfile.self, TripRecord.self, TripTemplate.self, ParkingSpot.self])
        store = try! ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let profile = IntelligenceProfile()
        let now = Date.now
        profile.routines = [
            LearnedRoutine(name: "Morning lab", weekdays: [.monday, .wednesday],
                           timeZoneID: "America/Chicago",
                           typicalDepartureMinuteOfDay: .estimated(490, confidence: 0.8, sampleCount: 9))
        ]
        profile.energyBaselines.drive = .estimated(14.4, confidence: 0.84, sampleCount: 18)
        profile.prepOverhead = .estimated(95, confidence: 0.8, sampleCount: 10)
        profile.exitOverhead = .estimated(35, confidence: 0.7, sampleCount: 8)
        profile.adaptiveReserve = .init(isEnabled: true, minimumSoCPercent: 8, maximumSoCPercent: 18,
                                        uncertaintyWeight: 0.6)
        ride.data.reserve = .estimated(12, confidence: 0.7, sampleCount: 8)
        store.mainContext.insert(profile)
        let route = TripTemplate(name: "Campus loop", stops: [])
        route.isPreferred = true
        store.mainContext.insert(route)
        store.mainContext.insert(ParkingSpot(id: "preview", source: .user,
            coordinate: GeoCoordinate(latitude: 30.62, longitude: -96.34),
            name: "North entrance", buildingFavoriteKey: "Library"))

        for i in 0..<10 {
            let date = now.addingTimeInterval(Double(i - 10) * 86_400)
            let capacity = ProvenancedValue<Double>.estimated(355 - Double(i) * 1.2,
                                                               confidence: 0.82, sampleCount: i + 1)
            profile.usableCapacityWh = capacity
            profile.capacityHistory.append(.init(recordedAt: date, usableWh: capacity,
                                                  chargeCycles: .measured(28 + i, at: date)))
            let confidence = i == 2 ? 0.4 : 0.84
            let error = Double([6, 4, 7, 3, 2, 5, 3, 1, 2, 1][i])
            let predicted = TripMetrics(
                arrival: .estimated(date.addingTimeInterval(720), confidence: confidence, sampleCount: i),
                energyWh: .estimated(30, confidence: confidence, sampleCount: i),
                arrivalSoCPercent: .estimated(72, confidence: confidence, sampleCount: i))
            let end = date.addingTimeInterval(720 + error * 30)
            let actual = TripMetrics(arrival: .measured(end, at: end),
                                     energyWh: .measured(30 + error, at: end),
                                     arrivalSoCPercent: .measured(72 - error, at: end))
            let trip = TripRecord(rideStartedAt: date, predicted: predicted, actual: actual)
            trip.distanceMiles = .measured(2, at: end)
            store.mainContext.insert(trip)
        }
        ride.positiveMeansDraw = true
        var data = ride.data
        data.connected = true
        data.telemetry.chargeCycles = .measured(37, at: now)
        data.telemetry.cellGroupVoltages = .measured(
            [3.924, 3.918, 3.920, 3.922, 3.926, 3.921, 3.932, 3.928, 3.929, 3.923], at: now)
        for (i, drop) in [0, 0.3, 0.5, 0.42, 0.8, 0.7, 0.48, 0.26, 0.15].enumerated() {
            let time = now.addingTimeInterval(Double(i - 8))
            data.telemetry.batteryVoltage = .measured(39.4 - drop, at: time)
            data.telemetry.powerWatts = .measured(drop * 500, at: time)
            ride.data = data
        }
    }

    var body: some View {
        Group {
            if battery { BatteryHealthView(ride: ride) }
            else { IntelligenceDashboardView(ride: ride) }
        }
        .modelContainer(store)
        .defaultAppStorage(UserDefaults(suiteName: "preview.drawers") ?? .standard)
    }
}

#Preview("Battery under load") { DrawerPreview(battery: true) }
#Preview("Learned profile") { DrawerPreview(battery: false) }
#Preview("New rider") {
    IntelligenceDashboardView(ride: CockpitRide())
        .modelContainer(for: [TripRecord.self, TripTemplate.self, ParkingSpot.self, IntelligenceProfile.self],
                        inMemory: true)
}
#endif
