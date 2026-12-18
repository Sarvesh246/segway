import Foundation

extension ScooterBLEActor {
    func snapshot() -> (UUID?, UInt16, UInt16, ScooterTelemetry, Double?) {
        var sample = latest
        let now = Date()
        sample.speedMPH = sample.speedMPH.expiring(after: 1.5, now: now)
        // Dashboard reads normally repeat every 2.5 seconds. Allow several retries.
        sample.stateOfChargePercent = sample.stateOfChargePercent.expiring(after: 15, now: now)
        sample.isLocked = sample.isLocked.expiring(after: 15, now: now)
        sample.rideMode = sample.rideMode.expiring(after: 15, now: now)
        sample.walkMode = sample.walkMode?.expiring(after: 15, now: now)
        sample.ambient.enabled = sample.ambient.enabled.expiring(after: 15, now: now)
        sample.batteryVoltage = sample.batteryVoltage.expiring(after: 15, now: now)
        return (session, handshake.lastTX, handshake.lastRX, sample, roundTripMs)
    }

    func startPolling(session: UUID) {
        latest = .unavailable(reason: "Waiting for scooter")
        if (try? registers.resolve(.socPercent)) != nil {
            pollTasks.append(Task { [weak self] in
                guard let self else { return }
                await self.sampleStandby(session)
                await self.sampleSpeed(session)
                await self.beginTelemetry(session)
            })
        } else {
            pollTasks.append(Task { [weak self] in
                guard let self else { return }
                await self.sampleSpeed(session)
                await self.beginTelemetry(session)
            })
        }
    }

    private func beginTelemetry(_ id: UUID) {
        guard session == id, !Task.isCancelled else { return }
        let session = id
        poll(every: .milliseconds(350)) { actor, _ in
            await actor.sampleSpeed(session)
        }
        poll(every: .milliseconds(2500)) { actor, tick in
            if tick > 0 { await actor.refreshPowerIfMapped(session) }
            await actor.sampleDashboard(session, full: tick % 5 == 0)
        }
        poll(every: .seconds(30)) { actor, _ in
            await actor.sampleCells(session)
        }
    }

    func stopPolling() {
        pollTasks.forEach { $0.cancel() }
        pollTasks.removeAll()
    }

    private func sampleCells(_ id: UUID) async {
        guard latest.isScooterAwake.live != false else { return }
        let cells = await read(.cellsVolts, session: id, fast: false)
        guard session == id, latest.isScooterAwake.live != false else { return }
        if cells.live != nil { latest.cellGroupVoltages = cells }
    }

    private func sampleSpeed(_ id: UUID) async {
        guard latest.isScooterAwake.live != false else { return }
        let fast = isRiding == true
        guard fast || (try? registers.resolve(.speedMPH)) != nil else { return }
        if !fast, case .measured(let stamp) = latest.speedMPH.provenance,
           Date().timeIntervalSince(stamp) < 0.55 { return }
        let speed = await read(fast ? fastSpeedKey : .speedMPH, session: id, fast: fast)
        guard session == id, latest.isScooterAwake.live != false, fast == (isRiding == true) else { return }
        latest.speedMPH = speed
        if let mph = speed.live {
            latest.isScooterAwake = .measured(true, at: Date())
            setRiding(mph != 0)
        } else if !fast { isRiding = nil }
    }

    private func refreshPowerIfMapped(_ id: UUID) async {
        if (try? registers.resolve(.socPercent)) != nil { await sampleStandby(id) }
    }

    private func sampleDashboard(_ id: UUID, full: Bool) async {
        guard latest.isScooterAwake.live != false else { return }
        let hasSOC = (try? registers.resolve(.socPercent)) != nil
        let hasGear = (try? registers.resolve(.gear)) != nil
        guard hasSOC || hasGear else { return }
        let charge: ProvenancedValue<Double>
        if hasSOC {
            charge = await read(.socPercent, session: id, fast: false)
        } else {
            charge = .unavailable(reason: "Unmapped")
        }
        guard session == id, latest.isScooterAwake.live != false else { return }
        if charge.live != nil { latest.stateOfChargePercent = charge }
        if hasSOC && charge.live == nil {
            await sampleStandby(id)
            return
        }
        let gear: ProvenancedValue<E3Gear>
        if hasGear {
            gear = await read(.gear, session: id, fast: false)
        } else {
            gear = .unavailable(reason: "Unmapped")
        }
        guard session == id, latest.isScooterAwake.live != false else { return }
        if gear.live != nil {
            latest.walkMode = gear.map { $0 == .walk }
            if let mode = gear.live?.riding { latest.rideMode = gear.map { _ in mode } }
            else { latest.rideMode = .unavailable(reason: "Walk mode") }
        }
        guard charge.live != nil || gear.live != nil else {
            await sampleStandby(id)
            return
        }
        latest.isScooterAwake = .measured(true, at: Date())
        let voltage = await read(.voltage, session: id, fast: false)
        guard session == id, latest.isScooterAwake.live != false else { return }
        if voltage.live != nil { latest.batteryVoltage = voltage }
        let ambientOn = await read(.ambientEnabled, session: id, fast: false)
        guard session == id, latest.isScooterAwake.live != false else { return }
        if ambientOn.live != nil { latest.ambient.enabled = ambientOn }
        let tailLight = await read(.tailLightMode, session: id, fast: false)
        guard session == id, latest.isScooterAwake.live != false else { return }
        if tailLight.live != nil { latest.tailLightMode = tailLight }
        await sampleLockState(id)
        guard full || latest.ambient.drive.live == nil else { return }
        let distance = await read(.odometerMiles, session: id, fast: false)
        guard session == id, latest.isScooterAwake.live != false else { return }
        if distance.live != nil { latest.odometerMiles = distance }
        let ecoEffect = await read(.ambientEco, session: id, fast: false)
        guard session == id, latest.isScooterAwake.live != false else { return }
        if ecoEffect.live != nil { latest.ambient.eco = ecoEffect }
        let driveEffect = await read(.ambientDrive, session: id, fast: false)
        guard session == id, latest.isScooterAwake.live != false else { return }
        if driveEffect.live != nil { latest.ambient.drive = driveEffect }
        let sportEffect = await read(.ambientSport, session: id, fast: false)
        guard session == id, latest.isScooterAwake.live != false else { return }
        if sportEffect.live != nil { latest.ambient.sport = sportEffect }
        let guardMode = await read(.guardModeEnabled, session: id, fast: false)
        guard session == id, latest.isScooterAwake.live != false else { return }
        if guardMode.live != nil { latest.guardModeEnabled = guardMode }
        let cycles = await read(.cycles, session: id, fast: false)
        guard session == id, latest.isScooterAwake.live != false else { return }
        if cycles.live != nil { latest.chargeCycles = cycles }
        let controllerTemp = await read(.controllerCelsius, session: id, fast: false)
        guard session == id, latest.isScooterAwake.live != false else { return }
        if controllerTemp.live != nil { latest.controllerTemperatureCelsius = controllerTemp }
        let batteryTemp = await read(.batteryCelsius, session: id, fast: false)
        guard session == id, latest.isScooterAwake.live != false else { return }
        if batteryTemp.live != nil { latest.batteryTemperatureCelsius = batteryTemp }
    }

    @discardableResult
    func sampleStandby(_ id: UUID) async -> Bool? {
        guard session == id, let acc = await readBLEWord(index: 0x4D, session: id) else { return nil }
        if acc == 0 {
            // Never let a contradictory power response clear the moving interlock.
            guard isRiding != true else { return nil }
            if latest.isScooterAwake.live != false {
                latest = .unavailable(reason: "Scooter in standby")
            }
            isRiding = false
        }
        latest.isScooterAwake = .measured(acc != 0, at: Date())
        if acc == 0 || latest.isLocked.live == nil { await sampleLockState(id) }
        return acc != 0
    }

    private func sampleLockState(_ id: UUID) async {
        let req = Frame(source: ScooterBLEConstants.app, destination: ScooterBLEConstants.ble,
                        opcode: .read, index: 0x1C, payload: Data([2]))
        guard let opened = try? await enqueue(req), session == id,
              let frame = try? codec.parse(opened.plain), frame.payload.count >= 2 else { return }
        let val = word(frame.payload)
        if val == 0 || val == 1 {
            latest.isLocked = .measured(val == 1, at: Date())
        }
    }

    private func poll(every interval: Duration, _ work: @escaping @Sendable (ScooterBLEActor, Int) async -> Void) {
        pollTasks.append(Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                if let self { await work(self, tick) } else { return }
                tick += 1
                do { try await Task.sleep(for: interval) } catch { return }
            }
        })
    }
}
