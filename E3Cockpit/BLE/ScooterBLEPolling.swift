import Foundation

extension ScooterBLEActor {
    func snapshot() -> (UUID?, UInt16, UInt16, ScooterTelemetry, Double?) {
        var sample = latest
        if case .measured(let stamp) = sample.speedMPH.provenance,
           let value = sample.speedMPH.value, Date().timeIntervalSince(stamp) > 1.5 {
            sample.speedMPH = .stale(value, lastMeasured: stamp)
        }
        return (session, handshake.lastTX, handshake.lastRX, sample, roundTripMs)
    }

    func startPolling(session: UUID) {
        latest = .unavailable(reason: "Waiting for scooter")
        poll(every: .milliseconds(220)) { actor in
            await actor.sampleSpeed(session)
        }
        poll(every: .seconds(2)) { actor in
            await actor.sampleDashboard(session)
        }
        poll(every: .seconds(30)) { actor in
            let cells = await actor.read(.cellsVolts, session: session, fast: false)
            await actor.storeCells(cells, session)
        }
    }

    private func storeCells(_ cells: ProvenancedValue<[Double]>, _ id: UUID) {
        guard session == id else { return }
        latest.cellGroupVoltages = cells
    }

    private func sampleSpeed(_ id: UUID) async {
        let fast = isRiding == true
        guard fast || (try? registers.resolve(.speedMPH)) != nil else { return }
        if !fast, case .measured(let stamp) = latest.speedMPH.provenance,
           Date().timeIntervalSince(stamp) < 0.55 { return }
        let speed = await read(fast ? fastSpeedKey : .speedMPH, session: id, fast: fast)
        guard session == id, !fast || isRiding == true else { return }
        latest.speedMPH = speed
        if let mph = speed.live { setRiding(mph > 0) }
        else { isRiding = nil }
    }

    private func sampleDashboard(_ id: UUID) async {
        let charge = await read(.socPercent, session: id, fast: false)
        guard session == id else { return }
        latest.stateOfChargePercent = charge
        let gear = await read(.gear, session: id, fast: false)
        guard session == id else { return }
        latest.walkMode = gear.map { $0 == .walk }
        if let mode = gear.live?.riding { latest.rideMode = gear.map { _ in mode } }
        else { latest.rideMode = .unavailable(reason: gear.live == .walk ? "Walk mode" : "Unknown mode") }
        let voltage = await read(.voltage, session: id, fast: false)
        guard session == id else { return }
        latest.batteryVoltage = voltage
        let distance = await read(.odometerMiles, session: id, fast: false)
        guard session == id else { return }
        latest.odometerMiles = distance
        let ambientOn = await read(.ambientEnabled, session: id, fast: false)
        guard session == id else { return }
        latest.ambient.enabled = ambientOn
        let ecoEffect = await read(.ambientEco, session: id, fast: false)
        guard session == id else { return }
        latest.ambient.eco = ecoEffect
        let driveEffect = await read(.ambientDrive, session: id, fast: false)
        guard session == id else { return }
        latest.ambient.drive = driveEffect
        let sportEffect = await read(.ambientSport, session: id, fast: false)
        guard session == id else { return }
        latest.ambient.sport = sportEffect
        let tailLight = await read(.tailLightMode, session: id, fast: false)
        guard session == id else { return }
        latest.tailLightMode = tailLight
        let guardMode = await read(.guardModeEnabled, session: id, fast: false)
        guard session == id else { return }
        latest.guardModeEnabled = guardMode
        let cycles = await read(.cycles, session: id, fast: false)
        guard session == id else { return }
        latest.chargeCycles = cycles
        let controllerTemp = await read(.controllerCelsius, session: id, fast: false)
        guard session == id else { return }
        latest.controllerTemperatureCelsius = controllerTemp
        let batteryTemp = await read(.batteryCelsius, session: id, fast: false)
        guard session == id else { return }
        latest.batteryTemperatureCelsius = batteryTemp
    }

    private func poll(every interval: Duration, _ work: @escaping @Sendable (ScooterBLEActor) async -> Void) {
        pollTasks.append(Task { [weak self] in
            while !Task.isCancelled {
                if let self { await work(self) } else { return }
                do { try await Task.sleep(for: interval) } catch { return }
            }
        })
    }
}
