import Foundation
import SwiftData

extension AppState {
    func applyLiveTelemetry(_ telemetry: ScooterTelemetry, tx: UInt16? = nil, rx: UInt16? = nil, rttMs: Double? = nil) {
        let date = Date()
        isBLEConnected = true
        if let tx { txCounter = .measured(tx, at: date) }
        if let rx { rxCounter = .measured(rx, at: date) }
        if let rttMs { lastRTTMilliseconds = .measured(rttMs, at: date) }
        var next = ride.data
        next.connected = true
        // A missed poll while riding isn't evidence of a stop.
        next.awaitingStop = telemetry.speedMPH.live.map { $0 != 0 } ?? next.moving
        next.telemetry = telemetry
        if next.moving, let rawWatts = telemetry.powerWatts.live { ride.learnPowerDirection(rawWatts) }
        updateCharging(&next, telemetry: telemetry, at: date)
        ride.data = next
        if next.stopped { evaluateProximityUnlock(telemetry, moving: next.moving, at: date) }
        if let alert = ride.antiTheft.evaluateTelemetry(telemetry, now: date) {
            emitCommandMessage(alert.message, isError: true, feedback: .error)
        }
        ride.powerStress = PowerWatchdog.evaluate(telemetry: telemetry)
        if next.moving {
            if !ride.motionMonitor.isMonitoring { ride.motionMonitor.start() }
            ride.motionMonitor.updateRideState(speedMPH: telemetry.speedMPH.live, coordinate: ride.riderPosition, now: date)
            if let pos = ride.riderPosition {
                let prevZoneID = ride.geofenceAlert?.zone.id
                let approach = ride.geofences.nearestApproach(to: pos)
                ride.geofenceAlert = approach
                if let approach, approach.zone.id != prevZoneID {
                    ride.speechCoordinator.haptics.play(.warningOrArrival)
                }
            }
            ride.roughSurfaceAhead = ride.motionMonitor.liveRoughnessScore >= 0.55
            if next.parking != nil {
                ride.data.parking = nil
                ride.data.photo = nil
                ParkedCardStore.clear(defaults)
            }
            activeDrawer = nil
            isPlannerPresented = false
            isCredentialImportPresented = false
            isCopilotPresented = false
            pendingLinkRoute = nil
            bleManager.showingChoices = false
        } else {
            if ride.motionMonitor.isMonitoring, ride.motionMonitor.impactPhase == .idle {
                ride.motionMonitor.stop()
            }
            ride.geofenceAlert = nil
            ride.roughSurfaceAhead = false
            if next.stopped, let actor = bleActor {
                Task { _ = await actor.syncScooterClocksIfNeeded() }
            }
        }
        ride.weatherAdvice = CommuteWeatherAdvisor.evaluate(
            window: ride.weatherWindow,
            nextDeparture: ride.data.departure?.plan.departure.value,
            coordinate: ride.riderPosition ?? ride.camera.value?.target,
            isHeadlightOn: telemetry.isHeadlightOn.live,
            isStationary: next.stopped,
            now: date
        )
        if ride.autoActivate { presentCockpit() }
    }

    private func updateCharging(_ next: inout ParkedSnapshot, telemetry: ScooterTelemetry, at date: Date) {
        guard next.stopped, let positiveIsDraw = ride.positiveMeansDraw,
              let rawWatts = telemetry.powerWatts.live else { return }
        let drawWatts = positiveIsDraw ? rawWatts : -rawWatts
        if drawWatts < -15 {
            var charging = next.charging ?? ParkedSnapshot.Charging(
                pluggedIn: .measured(true, at: date),
                watts: .measured(abs(drawWatts), at: date),
                eighty: .unavailable(reason: "Estimating…"),
                full: .unavailable(reason: "Estimating…"),
                guardEnabled: defaults.bool(forKey: "charge.guard"),
                tonight: nil
            )
            charging.pluggedIn = .measured(true, at: date)
            charging.watts = .measured(abs(drawWatts), at: date)
            next.charging = charging
        } else if drawWatts >= -5, next.charging?.pluggedIn.live == true {
            next.charging?.pluggedIn = .measured(false, at: date)
            next.charging?.watts = .measured(0, at: date)
        }
    }

    private func evaluateProximityUnlock(_ telemetry: ScooterTelemetry, moving: Bool, at date: Date) {
        guard !bleManager.isInBackground else { return }
        if let distance = defaults.object(forKey: "ble.proximityDistance") as? Double {
            ride.proximity.targetDistanceMeters = distance
        }
        guard ride.proximity.shouldTriggerUnlock(
            enabled: defaults.bool(forKey: "ble.proximityUnlock"),
            isLocked: telemetry.isLocked.live,
            isMoving: moving,
            now: date
        ) else { return }
        ride.proximity.markUnlockDispatched(at: date)
        performControl { await self.setScooterLocked(false) }
    }

    func handleBLEDisconnected(at date: Date = .now, reason: String? = nil) {
        let wasConnected = isBLEConnected
        let wasLocked = ride.data.telemetry.isLocked.live == true
        let parked = ride.data.stopped || ride.data.telemetry.isScooterAwake.live == false
        let location = parked && ride.showPosition ? ride.camera.live?.target : nil
        isBLEConnected = false
        controlBusy = false
        setBLEError(reason)
        if wasConnected,
           let tetherAlert = ride.antiTheft.handleUnexpectedDisconnect(
               wasLocked: wasLocked,
               wasExpectedPowerOff: bleManager.isExpectingPowerOff,
               now: date
           ) {
            emitCommandMessage(tetherAlert.message, isError: true, feedback: .error)
        }
        if controlMessage?.contains("Power off sent") != true {
            controlMessage = nil
            controlMessageIsError = false
        }
        txCounter = txCounter.displayed(connected: false)
        rxCounter = rxCounter.displayed(connected: false)
        lastRTTMilliseconds = lastRTTMilliseconds.displayed(connected: false)
        ride.data.awaitingStop = false
        ride.data.connected = false
        ride.planning.maps.removeAll()
        ride.planning.result = nil
        ride.data.telemetry = Self.markStale(ride.data.telemetry, fallbackDate: date)
        let repository = modelContainer.map { ParkingRepository(container: $0) }
        if let card = ride.proximity.recordDisconnectAutoPark(
            wasConnected: wasConnected,
            lastCoordinate: location,
            at: date,
            ride: ride,
            repository: repository
        ) {
            ParkedCardStore.save(card, to: defaults)
            linkLastRide(to: card, at: date)
        }
        if var charging = ride.data.charging {
            charging.pluggedIn = charging.pluggedIn.displayed(connected: false)
            charging.watts = charging.watts.displayed(connected: false)
            charging.eighty = charging.eighty.displayed(connected: false)
            charging.full = charging.full.displayed(connected: false)
            ride.data.charging = charging
        }
    }

    /// The current parking card, creating one when the rider photographs a locked scooter
    /// that is still connected.
    func parkingIDForPhoto() -> String? {
        if let id = ride.data.parking?.id { return id }
        guard ride.data.stopped, let coordinate = ride.riderPosition else {
            emitCommandMessage("Waiting for your location before saving the photo.", isError: true, feedback: .error)
            return nil
        }
        let card = ParkedCardItem(
            id: "autopark-\(UUID().uuidString)", title: "Parked E3 Pro", coordinate: coordinate, source: .user,
            parkedAt: .measured(.now, at: .now), isLocked: ride.data.telemetry.isLocked,
            walkDuration: .unavailable(reason: "Walk estimate pending")
        )
        ride.data.parking = card
        ParkedCardStore.save(card, to: defaults)
        return card.id
    }

    /// Attaches the parking spot to the ride that just ended there.
    private func linkLastRide(to card: ParkedCardItem, at date: Date) {
        guard let modelContainer else { return }
        let context = ModelContext(modelContainer)
        var latest = FetchDescriptor<TripRecord>(sortBy: [SortDescriptor(\.rideStartedAt, order: .reverse)])
        latest.fetchLimit = 1
        guard let record = try? context.fetch(latest).first, record.parkingSpotID == nil,
              date.timeIntervalSince(record.rideStartedAt) < 3 * 3_600 else { return }
        record.parkingSpotID = card.id
        try? context.save()
    }

    /// Brings back the last parking spot after a relaunch.
    func restoreParkedPhoto() {
        guard let modelContainer, !ride.data.moving else { return }
        if ride.data.parking == nil { ride.data.parking = ParkedCardStore.load(defaults) }
        guard let card = ride.data.parking, ride.data.photo == nil else { return }
        ride.proximity.restorePhoto(for: card, repository: ParkingRepository(container: modelContainer), ride: ride)
    }

    static func markStale(_ t: ScooterTelemetry, fallbackDate: Date) -> ScooterTelemetry {
        func stale<V: Sendable>(_ v: ProvenancedValue<V>) -> ProvenancedValue<V> {
            switch v.provenance {
            case .measured(let measuredAt):
                return v.value.map { .stale($0, lastMeasured: measuredAt) } ?? v
            case .estimated, .stale, .unavailable:
                return v
            }
        }
        var next = ScooterTelemetry(
            speedMPH: stale(t.speedMPH),
            batteryVoltage: stale(t.batteryVoltage),
            batteryCurrentAmps: stale(t.batteryCurrentAmps),
            powerWatts: stale(t.powerWatts),
            stateOfChargePercent: stale(t.stateOfChargePercent),
            controllerTemperatureCelsius: stale(t.controllerTemperatureCelsius),
            batteryTemperatureCelsius: stale(t.batteryTemperatureCelsius),
            rideMode: stale(t.rideMode),
            walkMode: t.walkMode.map { stale($0) },
            isLocked: stale(t.isLocked),
            isScooterAwake: stale(t.isScooterAwake),
            isHeadlightOn: stale(t.isHeadlightOn),
            underglow: stale(t.underglow),
            ambient: AmbientLighting(
                enabled: stale(t.ambient.enabled),
                eco: stale(t.ambient.eco),
                drive: stale(t.ambient.drive),
                sport: stale(t.ambient.sport)
            ),
            odometerMiles: stale(t.odometerMiles),
            chargeCycles: stale(t.chargeCycles),
            cellGroupVoltages: stale(t.cellGroupVoltages)
        )
        next.tailLightMode = stale(t.tailLightMode)
        next.guardModeEnabled = stale(t.guardModeEnabled)
        return next
    }
}
