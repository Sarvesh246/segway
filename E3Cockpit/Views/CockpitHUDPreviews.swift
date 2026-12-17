#if DEBUG
import SwiftUI

@MainActor
private func sampleRide(walking: Bool) -> CockpitRide {
    let ride = CockpitRide()
    let now = Date.now
    let here = GeoCoordinate(latitude: 30.6193, longitude: -96.3405)
    let turn = GeoCoordinate(latitude: 30.6198, longitude: -96.3399)
    let rack = GeoCoordinate(latitude: 30.6201, longitude: -96.3402)
    let door = GeoCoordinate(latitude: 30.6204, longitude: -96.3400)
    func estimate<T: Sendable>(_ value: T) -> ProvenancedValue<T> {
        .estimated(value, confidence: 0.8, sampleCount: 4)
    }
    ride.data.connected = true
    ride.data.telemetry.speedMPH = .measured(walking ? 0 : 18, at: now)
    ride.data.telemetry.rideMode = .measured(.sport, at: now)
    ride.data.telemetry.powerWatts = .measured(walking ? 0 : 610, at: now)
    ride.data.telemetry.isHeadlightOn = .measured(true, at: now)
    ride.data.telemetry.stateOfChargePercent = .measured(54, at: now)
    ride.data.reserve = estimate(16)
    ride.positiveMeansDraw = true
    ride.thermal = .measured(.normal, at: now)
    ride.camera = .measured(.init(target: walking ? rack : here, bearing: 36), at: now)
    ride.stop = CockpitStop(
        rack: .init(title: "Engineering", coordinate: rack), destination: "Lab 216",
        ride: .init(turn: estimate(.init(instruction: "Left in 250 ft", symbol: "arrow.turn.up.left")),
                    segments: [.init(points: [here, turn], gradePercent: estimate(4)),
                               .init(points: [turn, rack], gradePercent: estimate(13))],
                    distanceMiles: estimate(0.1), kind: .betaBicycle),
        walk: .init(turn: estimate(.init(instruction: "North entrance", symbol: "figure.walk")),
                    segments: [.init(points: [rack, door], gradePercent: estimate(1))],
                    distanceMiles: estimate(0.03), kind: .betaWalking),
        reachedRack: .measured(walking, at: now), eta: estimate(now.addingTimeInterval(180)),
        arrivalPercent: estimate(53), finalPercent: estimate(39), roundTrip: true,
        bufferMinutes: estimate(6)
    )
    ride.hasNext = true
    ride.send = { [weak ride] action in
        if case .headlight(let on) = action { ride?.data.telemetry.isHeadlightOn = .measured(on, at: .now) }
    }
    ride.navigate = { [weak ride] action in
        switch action {
        case .end: ride?.stop = nil
        case .next: ride?.stop?.reachedRack = .measured(true, at: .now)
        }
    }
    return ride
}

#Preview("Ride", traits: .landscapeLeft) {
    CockpitHUDView(ride: sampleRide(walking: false)) {}
}

#Preview("Walking handoff", traits: .portrait) {
    CockpitHUDView(ride: sampleRide(walking: true)) {}
}
#endif
