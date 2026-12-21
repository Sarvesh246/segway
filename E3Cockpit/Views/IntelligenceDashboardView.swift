import SwiftData
import SwiftUI

struct IntelligenceDashboardView: View {
    private typealias F = DesignSystem.Typography
    private typealias P = DesignSystem.Palette
    let ride: CockpitRide
    @Environment(\.modelContext) private var context
    @Query private var profiles: [IntelligenceProfile]
    @Query(sort: \TripRecord.rideStartedAt, order: .reverse) private var records: [TripRecord]
    @Query(sort: \TripTemplate.name) private var routes: [TripTemplate]
    @Query(filter: #Predicate<ParkingSpot> { $0.buildingFavoriteKey != nil }) private var racks: [ParkingSpot]
    @Query(sort: \SegmentStat.segmentHash) private var segments: [SegmentStat]
    @State private var editing: LearnedRoutine?
    @State private var reset: IntelligenceResetOption?
    @State private var selectedReplay: TripRecord?
    @State private var failed = false

    private let routineEngine = RoutineAndContextEngine()
    private let prepModel = DeparturePrepModel()
    private let parkingModel = ParkingIntelligenceModel()

    var body: some View {
        let comparisons = records.map(RideComparison.init)
        DrawerLayout(title: "Ride History & Insights", moving: ride.data.moving) {
            if records.isEmpty && profiles.isEmpty {
                Section {
                    ObsidianEmptyState(
                        icon: "scooter",
                        title: "No recorded rides yet",
                        subtitle: "Ride at least 50 m with GPS to save history privately on this iPhone."
                    )
                }.drawerRows()
                if !routes.isEmpty || !racks.isEmpty { preferences }
            } else {
                Label("Stored on this iPhone", systemImage: "iphone").drawerNote().drawerRows()
                if !records.isEmpty {
                    let roi = CommuteROILedger.summarize(records: records)
                    Section("Commute ROI & Efficiency Ledger") {
                        LabeledContent("Time saved vs. walking", value: "\(Int(roi.timeSavedMinutesVsWalk.rounded())) min")
                        LabeledContent("Wall energy used", value: String(format: "%.2f kWh", roi.totalKWh))
                        LabeledContent("Estimated charging cost", value: String(format: "$%.2f ($%.2f/full charge)", roi.chargingCostUSD, roi.costPerFullChargeUSD))
                        LabeledContent("Savings vs. rideshare", value: String(format: "$%.0f", roi.estimatedSavingsVsUberUSD))
                    }.drawerRows()
                    IntelligenceAccuracySummarySection(records: records)
                    AccuracyChartsSection(rides: comparisons)
                }
                // A profile without any ride only holds starting guesses; don't show them as learned.
                if let profile = profiles.first, !records.isEmpty {
                    rider(profile)
                    routines(profile)
                    IntelligenceSegmentsAndBinsSection(
                        segments: segments, bins: profile.seasonalEnergyBins, moving: ride.data.moving,
                        onPreferenceChange: { seg, pref in save { seg.preferenceFlags.preference = pref } },
                        onDeleteSegment: { seg in save { context.delete(seg) } },
                        onDeleteBin: { bin in save { profile.remove(id: bin.id, from: \.seasonalEnergyBins) } }
                    )
                    IntelligenceChargingAndCapacitySection(
                        profile: profile, moving: ride.data.moving,
                        onToggleWindow: { win, enabled in
                            save {
                                var updated = win
                                updated.isEnabled = enabled
                                profile.upsert(updated, in: \.chargingWindows)
                            }
                        },
                        onDeleteWindow: { win in save { profile.remove(id: win.id, from: \.chargingWindows) } }
                    )
                }
                preferences
                if let profile = profiles.first { resetControls(profile) }
                Section("Ride history") {
                    if comparisons.isEmpty {
                        ObsidianEmptyState(
                            icon: "clock.arrow.circlepath",
                            title: "No recorded rides yet",
                            subtitle: "Completed rides of 50 m or more appear here."
                        )
                    }
                    ForEach(comparisons) { comp in
                        Button {
                            selectedReplay = records.first(where: { $0.id == comp.id })
                        } label: {
                            RideHistoryRow(ride: comp)
                        }
                        .buttonStyle(.plain)
                    }
                }.drawerRows()
            }
        }
        .sheet(item: $selectedReplay) { record in
            RideReplaySheet(
                tripID: record.id,
                title: record.rideStartedAt.formatted(date: .abbreviated, time: .shortened),
                startedAt: record.rideStartedAt,
                distanceMiles: record.distanceMiles?.value,
                energyWh: record.actual.energyWh.value
            )
        }
        .sheet(item: $editing) { routine in
            RoutineEditor(ride: ride, routine: routine) { updated in
                guard let profile = profiles.first else { return }
                save { profile.upsert(updated, in: \.routines) }
            }
        }
        .alert("Couldn’t save the change", isPresented: $failed) {
            // The change is still pending in the store; retrying saves it.
            Button("Try again") { Task { save {} } }
            Button("OK", role: .cancel) {}
        }
    }

    @ViewBuilder private func rider(_ profile: IntelligenceProfile) -> some View {
        Section("Learned rider profile") {
            ForEach(RideMode.allCases, id: \.self) { mode in
                reading(mode.rawValue.capitalized, profile.energyBaselines[mode], "Wh/mi")
            }
            reading("Prep time", profile.prepOverhead.map { $0 / 60 }, "min")
            reading("Exit time", profile.exitOverhead.map { $0 / 60 }, "min")
            let sampleAlert = prepModel.departureAlert(
                latestDeparture: Date().addingTimeInterval(1_800),
                prepOverhead: profile.prepOverhead, exitOverhead: profile.exitOverhead
            )
            if let total = sampleAlert.totalOverheadSeconds.value {
                Text("Total departure buffer: \(Int((total / 60).rounded(.up))) min").drawerNote()
            }
            Text("Values with no rides behind them are starting estimates.").drawerNote()
        }.drawerRows()
        Section("Adaptive reserve & weights") {
            let reserve = profile.resolvedReserve
            reading("Planner reserve", ride.data.reserve, "%")
            Toggle("Adaptive reserve", isOn: Binding(
                get: { reserve.isEnabled ?? true },
                set: { value in
                    save {
                        var updated = profile.resolvedReserve
                        updated.isEnabled = value
                        profile.adaptiveReserve = updated
                    }
                }
            )).disabled(ride.data.moving)
            LabeledContent("Minimum", value: reserve.minimumSoCPercent.map { $0.formatted() + "%" } ?? "Default")
            LabeledContent("Maximum", value: reserve.maximumSoCPercent.map { $0.formatted() + "%" } ?? "Default")
            LabeledContent("Uncertainty weight", value: reserve.uncertaintyWeight?.formatted() ?? "Default")
            let w = profile.resolvedWeights
            Text("Route priorities · Time \(share(w.travelTime)) · Energy \(share(w.energy)) · Walking \(share(w.walking)) · Preferred paths \(share(w.preferredSegments))")
                .drawerNote()
        }.drawerRows()
    }

    private func share(_ weight: Double?) -> String {
        weight.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "default"
    }

    private func reading(_ name: String, _ value: ProvenancedValue<Double>, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            Text(name).drawerNote()
            TelemetryReadout(reading: value, font: F.detail) { Text("\($0, specifier: "%.1f") \(unit)") }
            if case .estimated(_, let samples) = value.provenance { Text("\(samples) samples").drawerNote() }
        }
    }

    private func routines(_ profile: IntelligenceProfile) -> some View {
        Section("Recognized routines") {
            if profile.routines.isEmpty { Text("No routines recognized yet.").drawerNote() }
            ForEach(profile.routines) { routine in
                Button { editing = routine } label: {
                    VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                        Label(routine.name, systemImage: "pencil")
                        TelemetryReadout(reading: routine.typicalDepartureMinuteOfDay, font: F.pill) {
                            Text("\(ClockText.minute($0)) · \(routineEngine.dayPattern(for: routine).rawValue)")
                        }
                    }
                }
                .disabled(ride.data.moving)
                .swipeActions {
                    Button("Delete", role: .destructive) { save { profile.remove(id: routine.id, from: \.routines) } }
                }
            }
        }.drawerRows()
    }

    @ViewBuilder private var preferences: some View {
        Section("Preferred routes") {
            if routes.isEmpty { Text("No saved route templates.").drawerNote() }
            ForEach(routes) { route in
                Toggle(route.name, isOn: Binding(get: { route.isPreferred }, set: { value in
                    save { route.isPreferred = value }
                })).disabled(ride.data.moving)
            }
        }.drawerRows()
        Section("Favorite racks") {
            if racks.isEmpty { Text("No building favorites.").drawerNote() }
            ForEach(racks) { rack in
                VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                    LabeledContent(rack.name ?? rack.id, value: rack.buildingFavoriteKey ?? "")
                    TelemetryReadout(reading: rack.estimatedWalkDuration, font: F.pill) {
                        Text("\(max(1, Int(($0 / 60).rounded()))) min walk")
                    }
                    if let alert = parkingModel.fasterRackAlert(currentSpot: rack, candidates: racks, destinationKey: rack.buildingFavoriteKey) {
                        Text(alert.reason).font(F.pill).foregroundStyle(P.caution)
                    }
                }
                .swipeActions {
                    Button("Unfavorite") { save { ParkingRepository.assignFavorite(nil, to: rack) } }.tint(P.caution)
                }
            }
        }.drawerRows()
    }

    private func resetControls(_ profile: IntelligenceProfile) -> some View {
        Section("Learning controls") {
            DisclosureGroup("Reset individual models") {
                ForEach(IntelligenceResetOption.allCases, id: \.self) { model in
                    Button("Reset \(model.rawValue)") { reset = model }.foregroundStyle(P.critical)
                }
            }
            .disabled(ride.data.moving)
            .confirmationDialog(
                "Reset \(reset?.rawValue ?? "")?",
                isPresented: Binding(get: { reset != nil }, set: { if !$0 { reset = nil } }),
                titleVisibility: .visible, presenting: reset
            ) { model in
                Button("Reset", role: .destructive) {
                    save { model.apply(to: profile, segments: segments, racks: racks, context: context) }
                }
            } message: { model in
                Text(model == .capacity ? "Clears capacity estimates and history. Rides are kept."
                                        : "Restores this model’s defaults. Rides are kept.")
            }
        }.drawerRows()
    }

    private func save(_ change: () -> Void) {
        guard !ride.data.moving else { return }
        change()
        do {
            try context.save()
            ride.refreshEnergyProfile(in: context)
        } catch { failed = true }
    }
}

private struct RoutineEditor: View {
    let ride: CockpitRide
    @State var routine: LearnedRoutine
    let commit: (LearnedRoutine) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        DrawerLayout(title: "Edit routine", moving: ride.data.moving) {
            Section("Name") { TextField("Routine name", text: $routine.name) }.drawerRows()
            Section("Days · \(routine.timeZoneID)") {
                ForEach(TripWeekday.allCases, id: \.self) { day in
                    Toggle(String(describing: day).capitalized, isOn: Binding(
                        get: { routine.weekdays.contains(day) },
                        set: { selected in
                            routine.weekdays.removeAll { $0 == day }
                            if selected { routine.weekdays.append(day) }
                        }
                    ))
                }
            }.drawerRows()
            Button("Save changes") { commit(routine); dismiss() }
                .disabled(routine.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || routine.weekdays.isEmpty)
                .drawerRows()
        }
    }
}
