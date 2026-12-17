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
    @State private var editing: LearnedRoutine?
    @State private var reset: Reset?
    @State private var failed = false

    private enum Reset: String, CaseIterable {
        case eco = "Eco", drive = "Drive", sport = "Sport", prep = "Prep time", exit = "Exit time"
        case capacity = "Battery capacity", reserve = "Adaptive reserve", seasonal = "Seasonal energy"
        case tradeoffs = "Route weights"

        func apply(to profile: IntelligenceProfile) {
            switch self {
            case .eco: profile.resetBaseline(for: .eco)
            case .drive: profile.resetBaseline(for: .drive)
            case .sport: profile.resetBaseline(for: .sport)
            case .prep: profile.resetPrepOverhead()
            case .exit: profile.resetExitOverhead()
            case .capacity:
                profile.resetUsableCapacity()
                profile.capacityHistory = []
            case .reserve: profile.adaptiveReserve = AdaptiveReserveParameters()
            case .seasonal: profile.seasonalEnergyBins = []
            case .tradeoffs: profile.tradeOffWeights = TripTradeOffWeights()
            }
        }
    }

    var body: some View {
        let comparisons = records.map(RideComparison.init)
        DrawerLayout(title: "Personal Intelligence", moving: ride.data.moving) {
            Label("Stored on this iPhone", systemImage: "iphone").drawerNote().drawerRows()
            AccuracyChartsSection(rides: comparisons)
            if let profile = profiles.first {
                rider(profile)
                routines(profile)
            } else {
                Section("Learned rider profile") {
                    Text("No local profile yet.").drawerNote()
                    Button("Create rider profile") { save { context.insert(IntelligenceProfile()) } }
                }.drawerRows()
                Section("Recognized routines") { Text("No routines yet.").drawerNote() }.drawerRows()
            }
            preferences
            if let profile = profiles.first {
                Section("Learning controls") {
                    DisclosureGroup("Reset individual models") {
                        ForEach(Reset.allCases, id: \.self) { model in
                            Button("Reset \(model.rawValue)") { reset = model }
                                .foregroundStyle(P.critical)
                        }
                    }
                    .confirmationDialog("Reset \(reset?.rawValue ?? "")?",
                        isPresented: Binding(get: { reset != nil }, set: { if !$0 { reset = nil } }),
                        titleVisibility: .visible, presenting: reset) { model in
                        Button("Reset", role: .destructive) { save { model.apply(to: profile) } }
                    } message: { model in
                        Text(model == .capacity ? "Clears capacity estimates and history. Rides are kept."
                                                : "Restores this model’s defaults. Rides are kept.")
                    }
                }.drawerRows()
            }
            Section("Ride history") {
                if comparisons.isEmpty { Text("No recorded rides.").drawerNote() }
                ForEach(comparisons) { RideHistoryRow(ride: $0) }
            }.drawerRows()
        }
        .sheet(item: $editing) { routine in
            RoutineEditor(ride: ride, routine: routine) { updated in
                guard let profile = profiles.first else { return }
                save { profile.upsert(updated, in: \.routines) }
            }
        }
        .alert("Couldn’t save the change", isPresented: $failed) {
            Button("Retry") { save {} }
        }
    }

    @ViewBuilder private func rider(_ profile: IntelligenceProfile) -> some View {
        Section("Learned rider profile") {
            ForEach(RideMode.allCases, id: \.self) { mode in
                reading(mode.rawValue.capitalized, profile.energyBaselines[mode], "Wh/mi")
            }
            reading("Prep time", profile.prepOverhead, "s")
            reading("Exit time", profile.exitOverhead, "s")
            Text("Zero samples indicate a starting estimate.").drawerNote()
        }.drawerRows()
        Section("Adaptive reserve") {
            let reserve = profile.adaptiveReserve
            reading("Planner reserve", ride.data.reserve, "%")
            LabeledContent("Adaptation", value: reserve.isEnabled.map { $0 ? "On" : "Off" } ?? "Default")
            LabeledContent("Minimum", value: reserve.minimumSoCPercent.map { $0.formatted() + "%" } ?? "Default")
            LabeledContent("Maximum", value: reserve.maximumSoCPercent.map { $0.formatted() + "%" } ?? "Default")
            LabeledContent("Uncertainty weight", value: reserve.uncertaintyWeight?.formatted() ?? "Default")
        }.drawerRows()
    }

    private func reading(_ name: String, _ value: ProvenancedValue<Double>, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
            Text(name).drawerNote()
            TelemetryReadout(reading: value, font: F.detail) { Text("\($0, specifier: "%.1f") \(unit)") }
            if case .estimated(_, let samples) = value.provenance {
                Text("\(samples) samples").drawerNote()
            }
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
                            Text(String(format: "%02d:%02d", $0 / 60, $0 % 60) + " · " + routine.timeZoneID)
                        }
                    }
                }
                .swipeActions {
                    Button("Delete", role: .destructive) {
                        save { profile.remove(id: routine.id, from: \.routines) }
                    }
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
                }))
            }
        }.drawerRows()
        Section("Favorite racks") {
            if racks.isEmpty { Text("No building favorites.").drawerNote() }
            ForEach(racks) { rack in
                LabeledContent(rack.name ?? rack.id, value: rack.buildingFavoriteKey ?? "")
                    .swipeActions {
                        Button("Unfavorite") {
                            save { ParkingRepository.assignFavorite(nil, to: rack) }
                        }.tint(P.caution)
                    }
            }
        }.drawerRows()
    }

    private func save(_ change: () -> Void) {
        guard !ride.data.moving else { return }
        change()
        do { try context.save() } catch { failed = true }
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
            Button("Save changes") {
                commit(routine)
                dismiss()
            }
            .disabled(routine.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || routine.weekdays.isEmpty)
            .drawerRows()
        }
    }
}
