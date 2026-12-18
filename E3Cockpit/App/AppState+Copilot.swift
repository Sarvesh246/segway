import Foundation

extension AppState {
    /// Runs only from the rider's tap on Copilot's confirmation button.
    /// Returns nil once the scooter is on, otherwise a message to show in the chat.
    func wakeForCopilot() async -> String? {
        guard !ride.data.moving else { return "Come to a stop first, then try again." }
        if !isBLEConnected {
            await connectBLE()
            await wait(seconds: 10) { isBLEConnected }
            guard isBLEConnected else {
                return lastBLEError ?? "I couldn’t reach your scooter. Move closer and try again."
            }
        }
        let outcome = await exclusive(busy: ControlWriteOutcome.skippedDuplicate) { await wakeScooter() }
        switch outcome {
        case .confirmed, .sent:
            // Give the first battery reading a moment to arrive before answering.
            await wait(seconds: 4) { ride.data.telemetry.stateOfChargePercent.live != nil }
            return nil
        case .readbackMismatch(let message):
            return message
        case .skippedDuplicate:
            return "Your scooter is busy with another command. Try again in a moment."
        case .blockedMovingOrStaleSpeed:
            return "Come to a stop first, then try again."
        case .blockedDisconnected, .writeFailed:
            return "The scooter didn’t take the command. Press its power button, then ask again."
        }
    }

    private func wait(seconds: Double, until ready: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !ready(), ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
    }
}
