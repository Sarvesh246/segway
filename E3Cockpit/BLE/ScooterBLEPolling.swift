import Foundation

extension ScooterBLEActor {
    func startPolling(session: UUID) {
        poll(every: nil) {
            _ = await $0.read(.serial, session: session, fast: false)
            _ = await $0.read(.firmware, session: session, fast: false)
            _ = await $0.read(.cycles, session: session, fast: false)
            _ = await $0.read(.cellsVolts, session: session, fast: false)
        }
        poll(every: .seconds(2)) {
            _ = await $0.read(.socPercent, session: session, fast: false)
            _ = await $0.read(.batteryCelsius, session: session, fast: false)
            _ = await $0.read(.controllerCelsius, session: session, fast: false)
            _ = await $0.read(.odometerMiles, session: session, fast: false)
            _ = await $0.read(.mode, session: session, fast: false)
            _ = await $0.read(.locked, session: session, fast: false)
        }
        let speedKey = fastSpeedKey
        poll(every: .milliseconds(220)) {
            _ = await $0.read(speedKey, session: session, fast: true)
            _ = await $0.read(.voltage, session: session, fast: true)
            _ = await $0.read(.currentAmps, session: session, fast: true)
            _ = await $0.read(.powerWatts, session: session, fast: true)
        }
    }

    private func poll(every interval: Duration?, _ work: @escaping @Sendable (ScooterBLEActor) async -> Void) {
        pollTasks.append(Task { [weak self] in
            repeat {
                if let interval {
                    do { try await Task.sleep(for: interval) } catch { return }
                }
                guard let self, !Task.isCancelled else { return }
                await work(self)
            } while interval != nil
        })
    }
}
