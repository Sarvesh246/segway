import Foundation
import SwiftData

enum LearningEligibility: Equatable, Sendable {
    case eligible
    case skipped(reason: String)
}

struct LearningCycleReport: Equatable, Sendable {
    let tripID: UUID
    let eligibility: LearningEligibility
    let acceptedUpdates: [String]
    let rejectedOutliers: [String]
}

enum IntelligenceResetScope: Sendable {
    case energyBaseline(RideMode?)
    case usableCapacity
    case overheads(prep: Bool, exit: Bool)
    case segments(segmentHash: String?)
    case parking(spotID: String?)
    case routines(id: UUID?)
    case tradeOffWeights
    case adaptiveReserve
    case chargingWindows(id: UUID?)
    case accuracyHistory
    case all
}

struct LearningSnapshot: Sendable {
    let capturedAt: Date
    let baselines: EnergyBaselines
    let usableCapacityWh: P3<Double>
    let adaptiveReservePercent: P3<Double>
    let prepOverhead: P3<TimeInterval>
    let exitOverhead: P3<TimeInterval>
    let tradeOffWeights: TripTradeOffWeights
    let seasonalBins: [SeasonalEnergyBin]
    let segmentIndex: [String: SegmentEstimate]
    let modeSpeeds: [RideMode: P3<Double>]
    let etaBiasSeconds: P3<TimeInterval>
}

@MainActor
protocol IntelligenceCoordinating {
    func processCompletedRide(_ record: TripRecord, batteryLog: BatteryLog?) -> LearningCycleReport
    func reset(_ scope: IntelligenceResetScope)
    func snapshot(at date: Date) -> LearningSnapshot
}

@MainActor
final class IntelligenceCoordinator: IntelligenceCoordinating {
    static let minEligibleMiles = 0.3
    static let minEligibleSeconds = 120.0
    static let emaAlpha = 0.20
    static let outlierSigmaLimit = 2.5
    static let minGatingSamples = 5
    static let minBatteryDerivedWh = 6.0

    let profile: IntelligenceProfile
    let segmentStore: SegmentPerformanceStore
    private(set) var etaModel = PersonalETAModel()
    private(set) var modeSpeeds: [RideMode: P3<Double>]
    private(set) var etaBiasSeconds: P3<TimeInterval>
    private(set) var intersectionWaitSeconds: P3<TimeInterval>
    private(set) var recentComparisons: [RideComparison] = []

    private var energyVariances: [RideMode: Double] = [.eco: 0, .drive: 0, .sport: 0]
    private var modeSpeedVariances: [RideMode: Double] = [.eco: 0, .drive: 0, .sport: 0]
    private var etaBiasVariance: Double = 0
    let observedSpeeds: [String: ProvenancedValue<Double>]
    private let modelContext: ModelContext?
    private let timeZone: TimeZone

    init(profile: IntelligenceProfile? = nil, modelContext: ModelContext? = nil, timeZone: TimeZone = .current,
         observedSpeeds: [String: ProvenancedValue<Double>] = [:]) {
        self.observedSpeeds = observedSpeeds
        self.modelContext = modelContext
        self.timeZone = timeZone
        if let profile {
            self.profile = profile
        } else if let modelContext, let fetched = try? modelContext.fetch(FetchDescriptor<IntelligenceProfile>()).first {
            self.profile = fetched
        } else {
            let created = IntelligenceProfile(); modelContext?.insert(created); self.profile = created
        }
        let saved = self.profile.learningVariances
        for mode in RideMode.allCases { energyVariances[mode] = saved["energy.\(mode.rawValue)"] ?? 0 }
        self.segmentStore = SegmentPerformanceStore(modelContext: modelContext)
        self.modeSpeeds = Dictionary(uniqueKeysWithValues: RideMode.allCases.map { ($0, PersonalETAModel.priorModeSpeed(for: $0)) })
        self.etaBiasSeconds = PersonalETAModel.priorBias()
        self.intersectionWaitSeconds = PersonalETAModel.priorIntersectionWait()
    }

    @discardableResult
    func processCompletedRide(_ record: TripRecord, batteryLog: BatteryLog? = nil) -> LearningCycleReport {
        _ = batteryLog
        // Step 2: Observe & Trigger Gate (> 0.3 mi OR > 120 s, AND >= 1 measured outcome)
        let miles = record.distanceMiles?.value.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let durationSeconds: TimeInterval? = record.actual.arrival.value.flatMap {
            let dt = $0.timeIntervalSince(record.rideStartedAt)
            return (dt.isFinite && dt > 0) ? dt : nil
        }
        let passesDistanceOrTime = (miles ?? 0) > Self.minEligibleMiles || (durationSeconds ?? 0) > Self.minEligibleSeconds
        let hasMeasuredOutcome = isMeasured(record.actual.arrival) || isMeasured(record.actual.energyWh) || isMeasured(record.actual.arrivalSoCPercent)

        guard passesDistanceOrTime && hasMeasuredOutcome else {
            let reason = !passesDistanceOrTime ? "Ride did not exceed 0.3 mi or 2 min" : "No measured arrival, energy, or SoC outcome"
            return LearningCycleReport(tripID: record.id, eligibility: .skipped(reason: reason), acceptedUpdates: [], rejectedOutliers: [])
        }

        // Step 3: Compare (recorded before outlier gating so accuracy metrics remain unbiased)
        recentComparisons = Array((recentComparisons + [RideComparison(record)]).suffix(30))

        // Step 4: Learn (2.5-sigma gated)
        var accepted: [String] = []
        var rejected: [String] = []
        let mode = record.rideMode.live
        // Ride energy is derived from the BMS charge drop, so it arrives labelled as an estimate.
        let fromBattery: Bool = {
            guard case .estimated = record.actual.energyWh.provenance,
                  isMeasured(record.actual.arrivalSoCPercent) else { return false }
            // The BMS reports whole percentages; ignore drops too small to mean anything.
            return (record.actual.energyWh.value ?? 0) >= Self.minBatteryDerivedWh
        }()
        let measuredEnergy = (isMeasured(record.actual.energyWh) || fromBattery) ? record.actual.energyWh.value : nil
        let measuredMiles = (record.distanceMiles.map(isMeasured) ?? false) ? miles : nil

        // Short distances are dominated by GPS drift and would clamp to an extreme rate.
        if let mode, let energy = measuredEnergy, let d = measuredMiles, d >= Self.minEligibleMiles,
           energy.isFinite, energy > 0 {
            let whPerMile = min(max(energy / d, 5.0), 45.0)
            var baseline = profile.energyBaselines[mode]
            var variance = energyVariances[mode] ?? 0
            if applyGatedEMA(observation: whPerMile, current: &baseline, variance: &variance) {
                profile.energyBaselines[mode] = baseline
                energyVariances[mode] = variance
                accepted.append("energyBaseline.\(mode.rawValue)")
            } else {
                rejected.append("energyBaseline.\(mode.rawValue)")
            }
        }

        if let mode, let d = measuredMiles, let dt = durationSeconds {
            let observedMPH = d / (dt / 3_600.0)
            var currentSpeed = modeSpeeds[mode] ?? PersonalETAModel.priorModeSpeed(for: mode)
            var variance = modeSpeedVariances[mode] ?? 0
            if etaModel.updateModeSpeed(observedMPH: observedMPH, mode: mode, current: &currentSpeed, variance: &variance) {
                modeSpeeds[mode] = currentSpeed
                modeSpeedVariances[mode] = variance
                accepted.append("eta.modeSpeed.\(mode.rawValue)")
            } else {
                rejected.append("eta.modeSpeed.\(mode.rawValue)")
            }
        }

        if case .estimated = record.predicted.arrival.provenance, isMeasured(record.actual.arrival),
           let predArrival = record.predicted.arrival.value, let actArrival = record.actual.arrival.value {
            let predSec = predArrival.timeIntervalSince(record.rideStartedAt)
            let actSec = actArrival.timeIntervalSince(record.rideStartedAt)
            if etaModel.updateSystematicBias(predictedSeconds: predSec, actualSeconds: actSec, current: &etaBiasSeconds, variance: &etaBiasVariance) {
                accepted.append("eta.systematicBias")
            } else {
                rejected.append("eta.systematicBias")
            }
        }

        let avgSpeed = (measuredMiles != nil && durationSeconds != nil) ? (measuredMiles! / (durationSeconds! / 3_600.0)) : nil
        let avgWhPerMile = (measuredEnergy != nil && measuredMiles != nil) ? (measuredEnergy! / measuredMiles!) : nil
        for hash in Set(record.hashedSegmentIDs) {
            let sample = observedSpeeds[hash]
            let stamp = sample.map { if case .measured(let date) = $0.provenance { return date }; return record.rideStartedAt }
            let outcome = segmentStore.observe(segmentHash: hash, at: stamp ?? record.rideStartedAt, timeZone: timeZone,
                observedSpeedMPH: sample?.live ?? avgSpeed, observedWhPerMile: avgWhPerMile)
            if outcome.accepted { accepted.append("segment.\(hash)") }
            if outcome.outlierRejected { rejected.append("segment.\(hash)") }
        }

        saveVariances()
        try? modelContext?.save()
        return LearningCycleReport(tripID: record.id, eligibility: .eligible, acceptedUpdates: accepted, rejectedOutliers: rejected)
    }

    func reset(_ scope: IntelligenceResetScope) {
        switch scope {
        case .energyBaseline(let mode):
            let targets = mode.map { [$0] } ?? RideMode.allCases
            for m in targets { profile.resetBaseline(for: m); energyVariances[m] = 0 }
        case .usableCapacity:
            profile.resetUsableCapacity(); profile.capacityHistory.removeAll()
        case .overheads(let prep, let exit):
            if prep { profile.resetPrepOverhead() }
            if exit { profile.resetExitOverhead() }
        case .segments(let segmentHash):
            segmentStore.reset(segmentHash: segmentHash)
        case .parking(let spotID):
            if let spots = try? modelContext?.fetch(FetchDescriptor<ParkingSpot>()) {
                for spot in spots where spotID == nil || spot.id == spotID {
                    spot.estimatedWalkDuration = .unavailable(reason: "Walk estimate reset")
                }
            }
        case .routines(let id):
            if let id { profile.remove(id: id, from: \.routines) } else { profile.routines.removeAll() }
        case .tradeOffWeights:
            profile.tradeOffWeights = nil
        case .adaptiveReserve:
            profile.adaptiveReserve = nil
        case .chargingWindows(let id):
            if let id { profile.remove(id: id, from: \.chargingWindows) } else { profile.chargingWindows.removeAll() }
        case .accuracyHistory:
            recentComparisons.removeAll()
            modeSpeeds = Dictionary(uniqueKeysWithValues: RideMode.allCases.map { ($0, PersonalETAModel.priorModeSpeed(for: $0)) })
            modeSpeedVariances = [.eco: 0, .drive: 0, .sport: 0]
            etaBiasSeconds = PersonalETAModel.priorBias(); etaBiasVariance = 0
            intersectionWaitSeconds = PersonalETAModel.priorIntersectionWait()
        case .all:
            for m in RideMode.allCases { profile.resetBaseline(for: m); energyVariances[m] = 0 }
            profile.resetUsableCapacity(); profile.capacityHistory.removeAll(); profile.seasonalEnergyBins.removeAll()
            profile.resetPrepOverhead(); profile.resetExitOverhead()
            profile.routines.removeAll(); profile.tradeOffWeights = nil
            profile.adaptiveReserve = nil; profile.chargingWindows.removeAll()
            segmentStore.reset(segmentHash: nil)
            reset(.parking(spotID: nil))
            reset(.accuracyHistory)
        }
        saveVariances()
        try? modelContext?.save()
    }

    func snapshot(at date: Date) -> LearningSnapshot {
        let fallbackSpeed = modeSpeeds[.drive]?.value ?? EnergyPredictor.speedMPH(for: .drive)
        let fallbackWh = profile.energyBaselines[.drive].value ?? 15.0
        let segments = segmentStore.allEstimates(at: date, timeZone: timeZone, fallbackSpeedMPH: fallbackSpeed, fallbackWhPerMile: fallbackWh)
        let records = (try? modelContext?.fetch(FetchDescriptor<TripRecord>(sortBy: [SortDescriptor(\.rideStartedAt, order: .reverse)]))) ?? []
        let rmse = (records.isEmpty ? ModelAccuracyTracker().summarize(recentComparisons) : ModelAccuracyTracker().summarize(records)).arrivalSoCPP.map(\.rmse)
        let reserve = DecisionAndReserveModel().adaptiveReservePercent(params: profile.resolvedReserve, socRMSEPercentPoints: rmse, defaultFloorPercent: 15.0)
        return LearningSnapshot(
            capturedAt: date, baselines: profile.energyBaselines, usableCapacityWh: EnergyPredictor.resolvedCapacityWh(learned: profile.usableCapacityWh),
            adaptiveReservePercent: reserve, prepOverhead: profile.prepOverhead, exitOverhead: profile.exitOverhead,
            tradeOffWeights: profile.resolvedWeights, seasonalBins: profile.seasonalEnergyBins,
            segmentIndex: segments, modeSpeeds: modeSpeeds, etaBiasSeconds: etaBiasSeconds)
    }

    private func saveVariances() {
        var values = profile.learningVariances
        for (mode, variance) in energyVariances { values["energy.\(mode.rawValue)"] = variance }
        profile.learningVariances = values
    }

    private func isMeasured<T: Sendable>(_ reading: P3<T>) -> Bool {
        if case .measured = reading.provenance { return true }
        return false
    }

    private func applyGatedEMA(observation x: Double, current: inout P3<Double>, variance: inout Double) -> Bool {
        let count: Int = { if case .estimated(_, let n) = current.provenance { return n }; return 0 }()
        guard count > 0, let prevMean = current.value else {
            current = .estimated(x, confidence: 1.0 / 6.0, sampleCount: 1)
            variance = 0
            return true
        }
        let sigma = max(sqrt(max(variance, 0)), PersonalEnergyModel.minSigmaWhPerMile)
        if count >= Self.minGatingSamples, abs(x - prevMean) / sigma > Self.outlierSigmaLimit { return false }
        let nextMean = (1 - Self.emaAlpha) * prevMean + Self.emaAlpha * x
        let nextVar = (1 - Self.emaAlpha) * variance + Self.emaAlpha * (x - prevMean) * (x - nextMean)
        let n = count + 1
        current = .estimated(nextMean, confidence: Double(n) / Double(n + 5), sampleCount: n)
        variance = max(0, nextVar)
        return true
    }
}
