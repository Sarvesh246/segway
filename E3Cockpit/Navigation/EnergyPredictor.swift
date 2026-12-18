import Foundation

struct EnergyPredictor: EnergyPredicting {
    static let metersPerMile = 1_609.344
    static let priorCapacityWh = 340.0

    static func speedMPH(for mode: RideMode) -> Double {
        switch mode {
        case .eco: 10
        case .drive: 15
        case .sport: 18
        }
    }

    static func speedMetersPerSecond(for mode: RideMode) -> Double {
        speedMPH(for: mode) * metersPerMile / 3_600
    }

    func predict(_ trace: RideTrace, inputs: EnergyInputs, learning: (any EnergyLearning)? = nil) -> EnergyReport {
        let segments = EnergySegment.make(for: trace)
        let capacity = [learning?.usableCapacityWh(at: trace.departure), inputs.usableWh]
            .compactMap { $0 }.first { positive($0) != nil } ?? Self.resolvedCapacityWh(learned: nil)
        let modes: [RideMode] = [.sport, .drive, .eco]
        let costs = modes.map { cost($0, trace: trace, segments: segments, inputs: inputs,
                                     capacity: capacity, learning: learning) }
        let chosen = costs.first { $0.mode == inputs.mode.value }
        let selected = chosen.map { energyEstimate($0, from: [inputs.mode.provenance, $0.wh.provenance]) }
            ?? .unavailable(reason: "Ride mode unavailable")
        let range = chosen.map { rangeBands($0, trace: trace, inputs: inputs, capacity: capacity) }
            ?? .unavailable(reason: "Ride mode unavailable")
        return EnergyReport(selected: selected, alternatives: costs.filter { $0.mode != chosen?.mode },
                            coaching: coaching(selected, alternatives: costs, reserve: inputs.reservePercent),
                            steep: steepGrades(segments), range: range)
    }

    private func cost(_ mode: RideMode, trace: RideTrace, segments: [EnergySegment]?,
                      inputs: EnergyInputs, capacity: P3<Double>, learning: (any EnergyLearning)?) -> ModeCost {
        let mph = Self.speedMPH(for: mode)
        guard let meters = positive(trace.meters), let bicycleSeconds = positive(trace.bicycleSeconds) else {
            let missing: P3<Double> = .unavailable(reason: "Route distance or duration unavailable")
            return ModeCost(mode: mode, seconds: missing, wh: missing, batteryPoints: missing, remainingPercent: missing)
        }
        let miles = meters / Self.metersPerMile
        let legSeconds = max(bicycleSeconds, miles / mph * 3_600)
        let totalSeconds = finite(legSeconds * (trace.returnDeparture == nil ? 1 : 2),
                                  from: [trace.meters.provenance, trace.bicycleSeconds.provenance])
        let wh = consumption(mode, mph: mph, miles: miles, legSeconds: legSeconds, trace: trace,
                             segments: segments, inputs: inputs, learning: learning)
        let points = combine(wh, capacity) { $0 / $1 * 100 }
        let charge = validatedPercent(inputs.chargePercent)
        return ModeCost(mode: mode, seconds: totalSeconds, wh: wh, batteryPoints: points,
                        remainingPercent: combine(charge, points, -))
    }

    private func consumption(_ mode: RideMode, mph: Double, miles: Double, legSeconds: Double,
                             trace: RideTrace, segments: [EnergySegment]?, inputs: EnergyInputs,
                             learning: (any EnergyLearning)?) -> P3<Double> {
        let rate = inputs.rates[mode]
        guard let segments, let mass = positive(inputs.massKg), let whPerMile = positive(rate),
              legSeconds.isFinite else {
            return .unavailable(reason: "Route geometry, mass or energy baseline unavailable")
        }
        let recovery = regenFraction(inputs.recovery)
        var evidence = [trace.meters.provenance, trace.bicycleSeconds.provenance, inputs.massKg.provenance,
                        rate.provenance]
        var totalWh = 0.0
        for segment in segments {
            // A gap in terrain or forecast falls back to flat, calm and mild for that segment only.
            let rise = segment.rise.value ?? 0
            let time = segment.departure.addingTimeInterval(segment.startFraction * legSeconds)
            let weather = weather(at: time, in: trace.weather)
            let sample = weather?.value ?? WeatherSample(start: time, end: time, fetchedAt: time, source: .openMeteo,
                                                         fahrenheit: 70, windMPH: 0, windFromDegrees: 0)
            let learned = learning?.multiplier(from: segment.from, to: segment.to, mode: mode)
            let seasonal = learning?.seasonalFactor(at: time, fahrenheit: sample.fahrenheit, mode: mode)
            let multiplier = positive(learned) ?? 1
            let cold = positive(seasonal) ?? (1 + 0.01 * max(0, 55 - sample.fahrenheit))
            let headwind = EnergySegment.headwindMPH(sample, from: segment.from, to: segment.to)
            let kernel = SegmentCostKernel(miles: miles * segment.fraction, riseMeters: rise, massKg: mass,
                                           speedMPH: mph, headwindMPH: headwind, baselineWhPerMile: whPerMile,
                                           learnedMultiplier: multiplier, seasonalFactor: cold,
                                           recoveryFraction: recovery, stops: segment.stops)
            totalWh += kernel.wattHours
            if segment.rise.value != nil { evidence.append(segment.rise.provenance) }
            if let weather, weather.value != nil { evidence.append(weather.provenance) }
            if let learned, positive(learned) != nil { evidence.append(learned.provenance) }
            if let seasonal, positive(seasonal) != nil { evidence.append(seasonal.provenance) }
        }
        return finite(totalWh, from: evidence)
    }

    private func weather(at time: Date, in window: WeatherWindow) -> P3<WeatherSample>? {
        func covers(_ reading: P3<WeatherSample>) -> Bool {
            guard let sample = reading.value else { return false }
            return sample.start <= time && time < sample.end && sample.fahrenheit.isFinite
                && sample.windMPH.isFinite && sample.windMPH >= 0
                && (sample.windMPH == 0 || (0...360).contains(sample.windFromDegrees))
        }
        if !isStale(window.current.provenance), covers(window.current) { return window.current }
        return window.hourly.first(where: covers)
    }

    private func regenFraction(_ recovery: P3<RecoveryLevel>) -> Double {
        guard case .measured = recovery.provenance, let level = recovery.value else { return 0 }
        switch level {
        case .low: return 0.15
        case .medium: return 0.175
        case .high: return 0.20
        }
    }

    private func steepGrades(_ segments: [EnergySegment]?) -> P3<[GradeSpan]> {
        guard let segments else { return .unavailable(reason: "Route geometry unavailable") }
        var grades: [GradeSpan] = []
        for segment in segments {
            guard let rise = segment.rise.value else { return .unavailable(reason: "Elevation profile incomplete") }
            let grade = rise / segment.horizontalMeters * 100
            guard grade.isFinite else { return .unavailable(reason: "Invalid grade") }
            if abs(grade) > 12 {
                grades.append(GradeSpan(fromMeters: segment.startMeters, toMeters: segment.endMeters,
                                        gradePercent: energyEstimate(grade, from: [segment.rise.provenance]),
                                        points: segment.points))
            }
        }
        return energyEstimate(grades, from: segments.map(\.rise.provenance))
    }

    private func coaching(_ selected: P3<ModeCost>, alternatives: [ModeCost], reserve: P3<Double>) -> P3<RideMode> {
        guard let choice = selected.value, choice.mode == .sport,
              let remaining = choice.remainingPercent.value, let threshold = validatedPercent(reserve).value,
              !isStale(selected.provenance), !isStale(choice.remainingPercent.provenance), !isStale(reserve.provenance),
              remaining < threshold else {
            return .unavailable(reason: "No current Sport reserve breach")
        }
        guard let feasible = alternatives.first(where: {
            $0.mode != .sport && !isStale($0.remainingPercent.provenance)
                && ($0.remainingPercent.value ?? -.infinity) >= threshold
        }) else { return .unavailable(reason: "Neither Drive nor Eco meets reserve") }
        return energyEstimate(feasible.mode, from: [selected.provenance, choice.remainingPercent.provenance,
                                              feasible.remainingPercent.provenance, reserve.provenance])
    }

    static func resolvedCapacityWh(learned: P3<Double>?) -> P3<Double> {
        if let learned, let value = learned.value, value.isFinite, value > 0 {
            return learned
        }
        return .estimated(priorCapacityWh, confidence: 0, sampleCount: 0)
    }

    static func resolvedReservePercent(
        profile: IntelligenceProfile?,
        recentRecords: [TripRecord],
        defaultFloorPercent: Double = 15.0
    ) -> P3<Double> {
        let params = profile?.resolvedReserve ?? AdaptiveReserveParameters()
        let rmse = ModelAccuracyTracker().summarize(recentRecords).arrivalSoCPP.map(\.rmse)
        return DecisionAndReserveModel().adaptiveReservePercent(
            params: params,
            socRMSEPercentPoints: rmse,
            defaultFloorPercent: defaultFloorPercent
        )
    }

    static func rangeBands(
        charge: P3<Double>,
        reserve: P3<Double>,
        capacity: P3<Double>,
        whPerMile: P3<Double>,
        mode: P3<RideMode>
    ) -> P3<EnergyRangeBands> {
        guard mode.value != nil else {
            return .unavailable(reason: "Ride mode unavailable")
        }
        guard let percent = charge.value, percent.isFinite, (0...100).contains(percent),
              let threshold = reserve.value, threshold.isFinite, (0...100).contains(threshold) else {
            return .unavailable(reason: "Charge or reserve outside 0–100% or unavailable")
        }
        guard let usableWh = capacity.value, usableWh.isFinite, usableWh > 0,
              let rate = whPerMile.value, rate.isFinite, rate > 0 else {
            return .unavailable(reason: "Capacity or energy rate unavailable")
        }
        let realistic = (max(0, percent - threshold) / 100 * usableWh) / rate
        // Planning scenarios based on ±20% consumption around the Wh/mi rate.
        let optimistic = realistic / 0.8
        let conservative = realistic / 1.2
        guard realistic.isFinite, optimistic.isFinite, conservative.isFinite else {
            return .unavailable(reason: "Invalid range")
        }
        return energyEstimate(
            EnergyRangeBands(optimistic: optimistic, realistic: realistic, conservative: conservative),
            from: [charge.provenance, reserve.provenance, capacity.provenance, whPerMile.provenance, mode.provenance]
        )
    }

    private func rangeBands(_ cost: ModeCost, trace: RideTrace, inputs: EnergyInputs,
                            capacity: P3<Double>) -> P3<EnergyRangeBands> {
        guard let meters = positive(trace.meters), let wh = positive(cost.wh) else {
            return .unavailable(reason: "Range requires a positive route cost and distance")
        }
        let miles = meters / Self.metersPerMile * (trace.returnDeparture == nil ? 1 : 2)
        let routeWhPerMile = finite(wh / miles, from: [cost.wh.provenance, trace.meters.provenance])
        return Self.rangeBands(
            charge: inputs.chargePercent,
            reserve: inputs.reservePercent,
            capacity: capacity,
            whPerMile: routeWhPerMile,
            mode: inputs.mode
        )
    }

    private func validatedPercent(_ input: P3<Double>) -> P3<Double> {
        guard let value = input.value, (0...100).contains(value) else {
            return .unavailable(reason: "Charge or reserve outside 0–100% or unavailable")
        }
        return input
    }

    private func positive(_ input: P3<Double>?) -> Double? {
        guard let value = input?.value, value.isFinite, value > 0 else { return nil }
        return value
    }

    private func combine(_ lhs: P3<Double>, _ rhs: P3<Double>, _ operation: (Double, Double) -> Double) -> P3<Double> {
        guard let a = lhs.value else { return lhs }
        guard let b = rhs.value else { return rhs }
        return finite(operation(a, b), from: [lhs.provenance, rhs.provenance])
    }

    private func finite(_ value: Double, from evidence: [DataProvenance]) -> P3<Double> {
        value.isFinite ? energyEstimate(value, from: evidence) : .unavailable(reason: "Energy calculation overflow")
    }

    private func isStale(_ evidence: DataProvenance) -> Bool {
        if case .stale = evidence { return true }
        return false
    }
}
