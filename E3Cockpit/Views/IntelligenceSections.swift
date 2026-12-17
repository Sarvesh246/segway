import SwiftData
import SwiftUI

struct IntelligenceAccuracySummarySection: View {
    private typealias F = DesignSystem.Typography
    private typealias P = DesignSystem.Palette
    let records: [TripRecord]

    var body: some View {
        let summary = ModelAccuracyTracker().summarize(records)
        Section("Rolling 30-ride accuracy") {
            metricRow("ETA", summary.etaMinutes, unit: "min")
            metricRow("Arrival SoC", summary.arrivalSoCPP, unit: "pp")
            metricRow("Energy", summary.energyWhPerMile, unit: "Wh/mi")
            if summary.hasWeakPredictions {
                Label("Low-confidence predictions detected", systemImage: "exclamationmark.triangle")
                    .font(F.pill)
                    .foregroundStyle(P.caution)
            }
        }.drawerRows()
    }

    private func metricRow(_ title: String, _ reading: P3<MetricAccuracy>, unit: String) -> some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            Text(title).drawerNote()
            TelemetryReadout(reading: reading, font: F.detail) { metric in
                Text("MAE \(metric.mae, specifier: "%.1f") · RMSE \(metric.rmse, specifier: "%.1f") \(unit)")
            }
            if let metric = reading.value {
                HStack(spacing: DesignSystem.Spacing.sm) {
                    Text("Bias \(metric.bias, specifier: "%+.1f") \(unit) · \(metric.sampleCount) rides").drawerNote()
                    if metric.hasWeakPredictions {
                        Text("\(metric.weakPredictionCount) weak")
                            .font(F.pill)
                            .foregroundStyle(P.caution)
                    }
                }
            }
        }
    }
}

struct IntelligenceSegmentsAndBinsSection: View {
    private typealias F = DesignSystem.Typography
    let segments: [SegmentStat]
    let bins: [SeasonalEnergyBin]
    let moving: Bool
    let onPreferenceChange: (SegmentStat, SegmentPreferenceFlags.Preference) -> Void
    let onDeleteSegment: (SegmentStat) -> Void
    let onDeleteBin: (SeasonalEnergyBin) -> Void

    var body: some View {
        Section("Learned route segments") {
            if segments.isEmpty { Text("No learned segments yet.").drawerNote() }
            ForEach(segments, id: \.persistentModelID) { segment in
                segmentRow(segment)
                    .swipeActions {
                        Button("Delete", role: .destructive) { onDeleteSegment(segment) }
                    }
            }
        }.drawerRows()
        if !bins.isEmpty {
            Section("Seasonal energy bins") {
                ForEach(bins) { bin in
                    VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                        Text("\(bin.season.rawValue.capitalized) · \(bin.rideMode?.rawValue.capitalized ?? "All modes")")
                            .drawerNote()
                        TelemetryReadout(reading: bin.whPerMile, font: F.detail) {
                            Text("\($0, specifier: "%.1f") Wh/mi")
                        }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { onDeleteBin(bin) }
                    }
                }
            }.drawerRows()
        }
    }

    private func segmentRow(_ segment: SegmentStat) -> some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            HStack {
                Text("Seg \(String(segment.segmentHash.prefix(6))) · \(segment.weekday.map { String(describing: $0).capitalized } ?? "Unknown") · \(segment.timeOfDay?.rawValue ?? "Unknown")")
                    .font(F.detail)
                Spacer()
                if segment.preferenceFlags.requiresDismount {
                    Text("Dismount").font(F.pill).foregroundStyle(DesignSystem.Palette.caution)
                }
            }
            TelemetryReadout(reading: segment.emaSpeedMPH, font: F.pill) {
                Text("\($0, specifier: "%.1f") mph · \(segment.sampleCount) samples")
            }
            Picker("Preference", selection: Binding(
                get: { segment.preferenceFlags.preference },
                set: { onPreferenceChange(segment, $0) }
            )) {
                Text("Prefer").tag(SegmentPreferenceFlags.Preference.prefer)
                Text("Neutral").tag(SegmentPreferenceFlags.Preference.neutral)
                Text("Avoid").tag(SegmentPreferenceFlags.Preference.avoid)
            }
            .pickerStyle(.segmented)
            .disabled(moving)
        }
    }
}

struct IntelligenceChargingAndCapacitySection: View {
    private typealias F = DesignSystem.Typography
    let profile: IntelligenceProfile
    let moving: Bool
    let onToggleWindow: (ChargingWindow, Bool) -> Void
    let onDeleteWindow: (ChargingWindow) -> Void

    var body: some View {
        Section("Battery capacity & aging") {
            TelemetryReadout(reading: profile.usableCapacityWh, font: F.detail) {
                Text("\($0, specifier: "%.1f") Wh usable")
            }
            Text("\(profile.capacityHistory.count) clean-temperature observations").drawerNote()
        }.drawerRows()
        if !profile.chargingWindows.isEmpty {
            Section("Learned charging windows") {
                ForEach(profile.chargingWindows) { window in
                    Toggle(isOn: Binding(
                        get: { window.isEnabled },
                        set: { onToggleWindow(window, $0) }
                    )) {
                        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                            Text(String(format: "%02d:%02d – %02d:%02d",
                                        window.startMinuteOfDay / 60, window.startMinuteOfDay % 60,
                                        window.endMinuteOfDay / 60, window.endMinuteOfDay % 60))
                                .font(F.detail)
                            if let target = window.targetSoCPercent {
                                Text("Target \(Int(target.rounded()))% SoC · \(window.timeZoneID)").drawerNote()
                            }
                        }
                    }
                    .disabled(moving)
                    .swipeActions {
                        Button("Delete", role: .destructive) { onDeleteWindow(window) }
                    }
                }
            }.drawerRows()
        }
    }
}

enum IntelligenceResetOption: String, CaseIterable {
    case eco = "Eco energy", drive = "Drive energy", sport = "Sport energy"
    case seasonal = "Seasonal energy", prep = "Prep time", exit = "Exit time"
    case segments = "Learned segments", parking = "Parking walk estimates"
    case routines = "Routines", tradeoffs = "Route weights"
    case reserve = "Adaptive reserve", charging = "Charging windows"
    case capacity = "Battery capacity", all = "All intelligence models"

    func apply(to profile: IntelligenceProfile, segments: [SegmentStat], racks: [ParkingSpot], context: ModelContext) {
        switch self {
        case .eco: profile.resetBaseline(for: .eco)
        case .drive: profile.resetBaseline(for: .drive)
        case .sport: profile.resetBaseline(for: .sport)
        case .seasonal: profile.seasonalEnergyBins = []
        case .prep: profile.resetPrepOverhead()
        case .exit: profile.resetExitOverhead()
        case .segments: segments.forEach { context.delete($0) }
        case .parking: racks.forEach { $0.estimatedWalkDuration = .unavailable(reason: "Walk estimate reset") }
        case .routines: profile.routines = []
        case .tradeoffs: profile.tradeOffWeights = nil
        case .reserve: profile.adaptiveReserve = nil
        case .charging: profile.chargingWindows = []
        case .capacity:
            profile.resetUsableCapacity()
            profile.capacityHistory = []
        case .all:
            for m in RideMode.allCases { profile.resetBaseline(for: m) }
            profile.seasonalEnergyBins = []
            profile.resetPrepOverhead()
            profile.resetExitOverhead()
            segments.forEach { context.delete($0) }
            racks.forEach { $0.estimatedWalkDuration = .unavailable(reason: "Walk estimate reset") }
            profile.routines = []
            profile.tradeOffWeights = nil
            profile.adaptiveReserve = nil
            profile.chargingWindows = []
            profile.resetUsableCapacity()
            profile.capacityHistory = []
        }
    }
}
