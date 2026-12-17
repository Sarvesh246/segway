import SwiftUI

#if DEBUG
private struct ParkedPreview: View {
    @State var data: ParkedSnapshot
    @State private var message: String?

    init(charging: Bool = false, stale: Bool = false) {
        let now = Date.now
        let sample = CockpitPreviewState.sample(referenceDate: now)
        var state = ParkedSnapshot(connected: !stale, departure: sample.proposedItinerary, parking: sample.parkedCard)
        let date = stale ? now.addingTimeInterval(-1800) : now
        state.parking?.parkedAt = stale ? .stale(date, lastMeasured: date) : .measured(date, at: date)
        state.telemetry.speedMPH = .measured(0, at: date)
        state.telemetry.stateOfChargePercent = .measured(72, at: date)
        state.telemetry.batteryVoltage = .measured(39.4, at: date)
        state.telemetry.isLocked = .measured(true, at: date)
        state.telemetry.isHeadlightOn = .measured(true, at: date)
        state.telemetry.rideMode = .measured(.drive, at: date)
        state.telemetry.underglow = .measured(.init(red: 52, green: 211, blue: 153), at: date)
        state.range = .estimated(.init(optimistic: 17, realistic: 14.2, conservative: 11), confidence: 0.8, sampleCount: 19)
        state.reserve = .estimated(15, confidence: 0.8, sampleCount: 19)
        state.errand = .estimated("Pick up your notebook after tomorrow’s lab.", confidence: 0.7, sampleCount: 3)
        if charging {
            state.charging = .init(
                pluggedIn: .measured(true, at: now), watts: .measured(68, at: now),
                eighty: .estimated(now.addingTimeInterval(1500), confidence: 0.8, sampleCount: 5),
                full: .estimated(now.addingTimeInterval(5700), confidence: 0.7, sampleCount: 5),
                guardEnabled: true, tonight: .estimated("Early class tomorrow", confidence: 1, sampleCount: 1)
            )
        }
        _data = State(initialValue: state)
    }

    var body: some View {
        ParkedDashboardView(data: data, send: { action in
            switch action {
            case .lock(let value): data.telemetry.isLocked = .measured(value, at: .now)
            case .headlight(let value): data.telemetry.isHeadlightOn = .measured(value, at: .now)
            case .mode(let mode): data.telemetry.rideMode = .measured(mode, at: .now)
            case .chargeGuard(let value): data.charging?.guardEnabled = value
            case .chooseRGB: data.telemetry.underglow = .measured(.init(red: 90, green: 120, blue: 255), at: .now)
            case .connectBLE: data.connected = true
            case .release: data.connected = false
            default: message = "Preview only"
            }
        }).preferredColorScheme(.dark).alert("Preview", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) { Button("OK") {} } message: { Text(message ?? "") }
    }
}

#Preview("Connected") { ParkedPreview() }
#Preview("Charging") { ParkedPreview(charging: true) }
#Preview("Disconnected / Stale") { ParkedPreview(stale: true) }
#endif
