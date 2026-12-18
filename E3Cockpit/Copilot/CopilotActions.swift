import Foundation

/// Something Copilot offers that only happens after the rider taps it.
enum CopilotAction: Equatable, Sendable {
    case wakeScooter
    case openLocationSettings
}

extension CockpitRide {
    var needsWake: Bool {
        !(data.connected && data.telemetry.isScooterAwake.live == true)
    }

    var canOfferWake: Bool {
        needsWake && !data.moving && copilotWake != nil
    }
}
