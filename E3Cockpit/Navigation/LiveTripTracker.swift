import Foundation
import Observation

@MainActor
@Observable
final class LiveTripTracker {
    struct RideTelemetrySample: Equatable, Sendable {
        var timestamp: Date
        var coordinate: GeoCoordinate
        var speedMPH: ProvenancedValue<Double>
        var powerWatts: ProvenancedValue<Double>
        var socPercent: ProvenancedValue<Double>
        var batteryVoltage: ProvenancedValue<Double>
        var segmentDistanceMeters: Double
    }

    struct RecalibrationState: Equatable, Sendable {
        var completedSegments: Int = 0
        var measuredWhUsed: ProvenancedValue<Double> = .unavailable(reason: "Awaiting 200m BMS sample")
        var recalibratedArrivalSoC: ProvenancedValue<Double> = .unavailable(reason: "Awaiting 200m BMS sample")
        var recalibratedFinalSoC: ProvenancedValue<Double> = .unavailable(reason: "Awaiting 200m BMS sample")
        var lastRecalibratedAt: Date?
    }

    static let recalibrationIntervalMeters: Double = 200
    static let rackArrivalRadiusMeters: Double = 18
    static let maxHorizontalAccuracyMeters: Double = 25
    static let maxSamples = 600

    private weak var ride: CockpitRide?
    private let location: any TripPositioning
    var locationDenied: Bool { (location as? TripLocation)?.isDenied == true }
    var allowsBackgroundLocationUpdates: Bool {
        (location as? TripLocation)?.allowsBackgroundLocationUpdates ?? isTracking
    }
    private var usableCapacityWh: Double
    private var capacityProvenance: DataProvenance
    private var plannedRouteWh: Double?
    private var returnLegWh: Double?
    private var segmentProfile: [(endMeters: Double, wh: Double)] = []
    /// Index into `segmentProfile` of the leg being ridden, set by route guidance.
    var activeLeg = 0
    /// Planned length captured once; the on-screen distance shrinks as the rider progresses.
    private var plannedLegMeters: Double?
    private(set) var baselineSoC: ProvenancedValue<Double> = .unavailable(reason: "No ride start SoC")
    private var baselineDistanceMeters: Double = 0
    private var lastCoordinate: GeoCoordinate?
    private var distanceSinceRecalibration: Double = 0
    private(set) var startedAt: Date?

    private(set) var isTracking = false
    private(set) var totalDistanceMeters: Double = 0
    private(set) var samples: [RideTelemetrySample] = []
    private(set) var recalibration = RecalibrationState()
    private(set) var observations = SegmentObservations()

    var distanceMiles: ProvenancedValue<Double> {
        guard let lastSample = samples.last else {
            return .unavailable(reason: "No GPS distance recorded")
        }
        return .measured(totalDistanceMeters / EnergyPredictor.metersPerMile, at: lastSample.timestamp)
    }

    init(
        ride: CockpitRide? = nil,
        location: any TripPositioning = TripLocation(),
        usableCapacityWh: Double = EnergyPredictor.priorCapacityWh,
        capacityProvenance: DataProvenance = .estimated(confidence: 0, sampleCount: 0)
    ) {
        self.ride = ride
        self.location = location
        self.usableCapacityWh = max(1, usableCapacityWh)
        self.capacityProvenance = capacityProvenance
    }

    func startTracking(
        plannedRouteWh: Double? = nil,
        usableCapacityWh: Double? = nil,
        capacityProvenance: DataProvenance? = nil,
        segmentProfile: [(endMeters: Double, wh: Double)] = [],
        returnLegWh: Double? = nil,
        now: Date = .now
    ) {
        if let usableCapacityWh, usableCapacityWh > 0 {
            self.usableCapacityWh = usableCapacityWh
        }
        if let capacityProvenance { self.capacityProvenance = capacityProvenance }
        self.plannedRouteWh = plannedRouteWh
        self.segmentProfile = segmentProfile
        self.returnLegWh = returnLegWh
        activeLeg = 0
        plannedLegMeters = ride?.stop?.ride.distanceMiles.value.map { $0 * EnergyPredictor.metersPerMile }
        startedAt = now
        totalDistanceMeters = 0
        baselineDistanceMeters = 0
        distanceSinceRecalibration = 0
        lastCoordinate = nil
        samples.removeAll()
        observations = SegmentObservations()
        recalibration = RecalibrationState()
        if let ride, ride.data.connected, let soc = ride.data.telemetry.stateOfChargePercent.live {
            baselineSoC = .measured(soc, at: now)
        } else {
            baselineSoC = .unavailable(reason: "Live BMS SoC unavailable at start")
        }
        isTracking = true
        location.track({ [weak self] coordinate, date, course, accuracy in
            guard let self else { return }
            let connected = self.ride?.data.connected ?? false
            let telemetry = self.ride?.data.telemetry ?? .unavailable(reason: "Scooter disconnected")
            self.ingestLocation(
                coordinate,
                at: date,
                course: course,
                accuracy: accuracy,
                telemetry: telemetry,
                connected: connected
            )
        }, failure: { [weak self] in
            self?.ride?.locationLost()
        })
    }

    func replaceSegmentProfile(_ segments: [(endMeters: Double, wh: Double)]) {
        segmentProfile = segments
    }

    @discardableResult
    func stopTracking(at date: Date = .now) -> TripMetrics {
        location.track(nil, failure: nil)
        isTracking = false
        if let ride { ride.camera = ride.camera.displayed(connected: false) }
        let endSoC = samples.last?.socPercent ?? .unavailable(reason: "No arrival SoC recorded")
        let sessionWh: P3<Double> = if let s0 = baselineSoC.live, let s1 = samples.last(where: { $0.socPercent.live != nil })?.socPercent.live {
            PlanningEvidence([capacityProvenance, .measured(date)]).value((s0 - s1) / 100.0 * usableCapacityWh)
        } else { recalibration.measuredWhUsed }
        return TripMetrics(arrival: .measured(date, at: date), energyWh: sessionWh, arrivalSoCPercent: endSoC)
    }

    func ingestLocation(
        _ coordinate: GeoCoordinate,
        at date: Date,
        course: Double,
        accuracy: Double,
        telemetry: ScooterTelemetry,
        connected: Bool
    ) {
        guard isTracking, coordinate.isValid, accuracy >= 0, accuracy <= Self.maxHorizontalAccuracyMeters,
              samples.last.map({ date > $0.timestamp }) ?? true else { return }
        ride?.cameraController.updateHeading(gpsCourse: course, compassHeading: nil,
                                             speedMPH: connected ? telemetry.speedMPH.live ?? 0 : 0)
        ride?.camera = .measured(.init(target: coordinate, bearing: max(0, course)), at: date)
        ride?.onValidatedFix?(coordinate, date, accuracy)

        let stepMeters = lastCoordinate?.distance(to: coordinate) ?? 0
        lastCoordinate = coordinate
        totalDistanceMeters += stepMeters
        distanceSinceRecalibration += stepMeters

        observations.append(coordinate, at: date, telemetry: telemetry,
                            riding: connected && ride?.stop?.walking != true && telemetry.walkMode?.live != true)

        let sample = RideTelemetrySample(
            timestamp: date,
            coordinate: coordinate,
            speedMPH: telemetry.speedMPH.displayed(connected: connected),
            powerWatts: telemetry.powerWatts.displayed(connected: connected),
            socPercent: telemetry.stateOfChargePercent.displayed(connected: connected),
            batteryVoltage: telemetry.batteryVoltage.displayed(connected: connected),
            segmentDistanceMeters: stepMeters
        )
        samples.append(sample)
        if samples.count > Self.maxSamples {
            samples.removeFirst(samples.count - Self.maxSamples)
        }

        if case .unavailable = baselineSoC.provenance, connected,
           let liveSoC = telemetry.stateOfChargePercent.live {
            baselineSoC = .measured(liveSoC, at: date)
            baselineDistanceMeters = totalDistanceMeters
        }

        checkRackArrival(at: coordinate, date: date)
        recalibrateIfNeeded(at: date, telemetry: telemetry, connected: connected)
    }

    private func checkRackArrival(at coordinate: GeoCoordinate, date: Date) {
        guard let stop = ride?.stop, !stop.walking else { return }
        if coordinate.distance(to: stop.rack.coordinate) <= Self.rackArrivalRadiusMeters {
            ride?.stop?.reachedRack = .measured(true, at: date)
        }
    }

    private func recalibrateIfNeeded(at date: Date, telemetry: ScooterTelemetry, connected: Bool) {
        guard distanceSinceRecalibration >= Self.recalibrationIntervalMeters else { return }
        // Only count a segment once a live battery reading can actually recalibrate it.
        guard connected, let liveSoC = telemetry.stateOfChargePercent.live,
              let startSoC = baselineSoC.live else {
            return
        }
        let completed = Int(distanceSinceRecalibration / Self.recalibrationIntervalMeters)
        distanceSinceRecalibration.formTruncatingRemainder(dividingBy: Self.recalibrationIntervalMeters)
        recalibration.completedSegments += completed
        recalibration.lastRecalibratedAt = date

        let consumedPoints = startSoC - liveSoC
        let consumedWh = (consumedPoints / 100.0) * usableCapacityWh
        recalibration.measuredWhUsed = PlanningEvidence([capacityProvenance, .measured(date)]).value(consumedWh)

        guard let remaining = remainingSegmentPredictedWh(observedWh: consumedWh) else {
            let missing: ProvenancedValue<Double> = .unavailable(reason: "Planned route energy unavailable")
            recalibration.recalibratedArrivalSoC = missing
            recalibration.recalibratedFinalSoC = missing
            return
        }
        let remainingPredictedWh = remaining.outboundWh
        let remainingPoints = (remainingPredictedWh / usableCapacityWh) * 100.0
        let arrivalEstimate = max(0, min(100, liveSoC - remainingPoints))
        let confidence = min(0.90, 0.50 + 0.07 * Double(recalibration.completedSegments))
        let est = ProvenancedValue<Double>.estimated(arrivalEstimate, confidence: confidence, sampleCount: recalibration.completedSegments)
        recalibration.recalibratedArrivalSoC = est
        let finalEst: ProvenancedValue<Double>
        if ride?.stop?.roundTrip == true || !segmentProfile.isEmpty {
            if !segmentProfile.isEmpty {
                // Legs after the active one, including the ride back.
                let finalPts = max(0, min(100, arrivalEstimate - ((remaining.returnWh ?? 0) / usableCapacityWh) * 100.0))
                finalEst = .estimated(finalPts, confidence: confidence, sampleCount: recalibration.completedSegments)
            } else if let returnWh = remaining.returnWh {
                let finalPts = max(0, min(100, arrivalEstimate - (returnWh / usableCapacityWh) * 100.0))
                finalEst = .estimated(finalPts, confidence: confidence, sampleCount: recalibration.completedSegments)
            } else {
                finalEst = .unavailable(reason: "Return leg energy unavailable")
            }
        } else {
            finalEst = est
        }
        recalibration.recalibratedFinalSoC = finalEst

        if ride?.stop != nil {
            ride?.stop?.arrivalPercent = est
            if finalEst.value != nil { ride?.stop?.finalPercent = finalEst }
        }
    }

    /// `outboundWh` runs to the end of the leg being ridden; `returnWh` covers every later leg.
    private func remainingSegmentPredictedWh(observedWh: Double) -> (outboundWh: Double, returnWh: Double?)? {
        let predictedSoFar: Double
        let toLegEnd: Double
        var later: Double?
        if !segmentProfile.isEmpty {
            let leg = min(max(0, activeLeg), segmentProfile.count - 1)
            let legStart = leg > 0 ? segmentProfile[leg - 1].endMeters : 0
            // GPS distance drifts from the plan, so keep the position inside the active leg.
            let position = min(max(totalDistanceMeters, legStart), segmentProfile[leg].endMeters)
            let consumed = plannedWh(upTo: position)
            predictedSoFar = max(0, consumed - plannedWh(upTo: baselineDistanceMeters))
            toLegEnd = max(0, segmentProfile.prefix(leg + 1).reduce(0) { $0 + $1.wh } - consumed)
            later = segmentProfile.dropFirst(leg + 1).reduce(0) { $0 + $1.wh }
        } else {
            guard let plannedRouteWh, plannedRouteWh > 0 else { return nil }
            if plannedLegMeters == nil {
                plannedLegMeters = ride?.stop?.ride.distanceMiles.value.map { $0 * EnergyPredictor.metersPerMile }
            }
            guard let plannedMeters = plannedLegMeters, plannedMeters > 0 else { return nil }
            let roundTrip = ride?.stop?.roundTrip == true
            let legWh = (roundTrip && returnLegWh == nil) ? plannedRouteWh / 2 : plannedRouteWh - (returnLegWh ?? 0)
            let covered = min(1.0, totalDistanceMeters / plannedMeters)
            predictedSoFar = legWh * max(0, covered - min(1.0, baselineDistanceMeters / plannedMeters))
            toLegEnd = legWh * (1 - covered)
            later = returnLegWh ?? (roundTrip ? plannedRouteWh / 2 : nil)
        }
        let scale = (predictedSoFar > 0.5 && observedWh > 0) ? min(2.0, max(0.5, observedWh / predictedSoFar)) : 1.0
        return (toLegEnd * scale, later.map { $0 * scale })
    }

    /// Interpolates within a leg; the profile has one entry per leg.
    private func plannedWh(upTo meters: Double) -> Double {
        var total = 0.0
        var start = 0.0
        for segment in segmentProfile {
            let length = segment.endMeters - start
            let share = length > 0 ? min(1, max(0, (meters - start) / length)) : 1
            total += segment.wh * share
            start = segment.endMeters
        }
        return total
    }
}
