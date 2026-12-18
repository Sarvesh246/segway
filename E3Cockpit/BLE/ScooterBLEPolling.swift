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
        sample.isScooterAwake = sample.isScooterAwake.expiring(after: 15, now: now)
        sample.batteryVoltage = sample.batteryVoltage.expiring(after: 15, now: now)
        sample.tailLightMode = sample.tailLightMode.expiring(after: 15, now: now)
        // Power, current and slower dashboard fields are refreshed every few polls.
        sample.powerWatts = sample.powerWatts.expiring(after: 15, now: now)
        sample.batteryCurrentAmps = sample.batteryCurrentAmps.expiring(after: 15, now: now)
        sample.ambient.eco = sample.ambient.eco.expiring(after: 60, now: now)
        sample.ambient.drive = sample.ambient.drive.expiring(after: 60, now: now)
        sample.ambient.sport = sample.ambient.sport.expiring(after: 60, now: now)
        sample.guardModeEnabled = sample.guardModeEnabled.expiring(after: 60, now: now)
        sample.odometerMiles = sample.odometerMiles.expiring(after: 60, now: now)
        sample.chargeCycles = sample.chargeCycles.expiring(after: 60, now: now)
        sample.controllerTemperatureCelsius = sample.controllerTemperatureCelsius.expiring(after: 60, now: now)
        sample.batteryTemperatureCelsius = sample.batteryTemperatureCelsius.expiring(after: 60, now: now)
        sample.cellGroupVoltages = sample.cellGroupVoltages.expiring(after: 90, now: now)
        return (session, handshake.lastTX, handshake.lastRX, sample, roundTripMs)
    }

    func ingestSignalQuality(rssi: Int) {
        guard rssi != 127, (-120...0).contains(rssi) else { return }
        if rssi < -84 {
            signalDegraded = true
        } else if rssi > -78, consecutiveReadTimeouts == 0 {
            signalDegraded = false
        }
        let degraded = signalDegraded
        BLEDiagnosticStore.shared.update {
            $0.rssiDBm = rssi
            $0.phase = degraded ? .degraded : .healthy
        }
    }

    func startPolling(session: UUID) {
        isPollingPaused = false
        latest = .unavailable(reason: "Checking scooter…")
        if (try? registers.resolve(.socPercent)) != nil {
            pollTasks.append(Task { [weak self] in
                guard let self else { return }
                await self.reconcilePowerState(session)
                await self.sampleSpeed(session, force: true)
                await self.sampleDashboard(session, full: true)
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
            let degraded = await actor.signalDegraded
            if degraded && tick % 2 != 0 { return }
            if tick > 0 { await actor.reconcilePowerState(session) }
            await actor.sampleDashboard(session, full: !degraded && tick % 5 == 0)
        }
        poll(every: .seconds(30)) { actor, _ in
            guard await !actor.signalDegraded else { return }
            await actor.sampleCells(session)
        }
    }

    func stopPolling() {
        pollTasks.forEach { $0.cancel() }
        pollTasks.removeAll()
    }

    func pauseForBackground() {
        guard session != nil, !isPollingPaused else { return }
        isPollingPaused = true
        stopPolling()
        let kept = queue.filter { $0.request.opcode != .read }
        let dropped = queue.filter { $0.request.opcode == .read }
        queue = kept
        for entry in dropped {
            if cancelledIDs.remove(entry.id) == nil {
                entry.wait.resume(throwing: CancellationError())
            }
        }
        if let current = inFlight, current.pending.request.opcode == .read {
            inFlight = nil
            current.timer.cancel()
            if cancelledIDs.remove(current.pending.id) == nil {
                current.pending.wait.resume(throwing: CancellationError())
            }
        }
    }

    func resumeFromBackground() {
        guard let id = session, handshake.state == .ready else { return }
        guard isPollingPaused || pollTasks.isEmpty else { return }
        isPollingPaused = false
        stopPolling()
        pollTasks.append(Task { [weak self] in
            guard let self else { return }
            await self.reconcilePowerState(id)
            await self.sampleSpeed(id, force: true)
            await self.sampleDashboard(id, full: true)
            await self.beginTelemetry(id)
        })
    }

    private func sampleCells(_ id: UUID) async {
        guard latest.isScooterAwake.live != false else { return }
        let cells = await read(.cellsVolts, session: id, fast: false)
        guard session == id, latest.isScooterAwake.live != false else { return }
        if cells.live != nil { latest.cellGroupVoltages = cells }
    }

    private func sampleSpeed(_ id: UUID, force: Bool = false) async {
        guard latest.isScooterAwake.live != false else { return }
        let fast = isRiding == true
        guard fast || (try? registers.resolve(.speedMPH)) != nil else { return }
        let minInterval: TimeInterval = signalDegraded ? 2.6 : 1.2
        if !force, !fast, case .measured(let stamp) = latest.speedMPH.provenance,
           Date().timeIntervalSince(stamp) < minInterval { return }
        let speed = await read(fast ? fastSpeedKey : .speedMPH, session: id, fast: fast)
        guard session == id, latest.isScooterAwake.live != false, fast == (isRiding == true) else { return }
        if speed.live != nil {
            latest.speedMPH = speed
            latest.isScooterAwake = .measured(true, at: Date())
            setRiding(speed.live != 0)
        } else if !fast {
            isRiding = nil
        }
    }

    @discardableResult
    func reconcilePowerState(_ id: UUID) async -> Bool? {
        guard session == id else { return nil }
        let acc = await readBLEWord(index: 0x4D, session: id)
        guard session == id else { return nil }
        if let acc, acc != 0 {
            latest.isScooterAwake = .measured(true, at: Date())
            BLEDiagnosticStore.shared.update { $0.lastPowerState = "Awake (0x4D=\(acc))" }
            if latest.isLocked.live == nil { await sampleLockState(id) }
            return true
        }
        // Controller evidence overrides an un-updated or zero 0x4D standby reading.
        let hasSOC = (try? registers.resolve(.socPercent)) != nil
        if hasSOC {
            let soc = await read(.socPercent, session: id, fast: false, allowStandbyProbe: true)
            guard session == id else { return nil }
            if soc.live != nil {
                latest.stateOfChargePercent = soc
                latest.isScooterAwake = .measured(true, at: Date())
                BLEDiagnosticStore.shared.update { $0.lastPowerState = "Awake (MCU SoC probe)" }
                if latest.isLocked.live == nil { await sampleLockState(id) }
                return true
            }
        } else if (try? registers.resolve(.speedMPH)) != nil {
            let speed = await read(.speedMPH, session: id, fast: false, allowStandbyProbe: true)
            guard session == id else { return nil }
            if let mph = speed.live {
                latest.speedMPH = speed
                latest.isScooterAwake = .measured(true, at: Date())
                setRiding(mph != 0)
                BLEDiagnosticStore.shared.update { $0.lastPowerState = "Awake (MCU speed probe)" }
                return true
            }
        }
        guard let acc, acc == 0 else { return nil }
        guard isRiding != true else { return nil }
        if latest.isScooterAwake.live != false {
            let savedLock = latest.isLocked
            latest = .unavailable(reason: "Scooter in standby")
            latest.isLocked = savedLock
        }
        isRiding = false
        latest.isScooterAwake = .measured(false, at: Date())
        BLEDiagnosticStore.shared.update { $0.lastPowerState = "Standby (confirmed)" }
        await sampleLockState(id)
        return false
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
        // One missed battery read shouldn't drop the whole cycle while the scooter is awake.
        if hasSOC && charge.live == nil {
            guard await sampleStandby(id) == true, session == id else { return }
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
        await reconcilePowerState(id)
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
