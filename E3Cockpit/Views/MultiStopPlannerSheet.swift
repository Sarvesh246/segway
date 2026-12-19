import SwiftData
import SwiftUI

struct MultiStopPlannerSheet: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics
    let ride: CockpitRide
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \TripTemplate.name) private var templatesData: [TripTemplate]
    @Query private var profiles: [IntelligenceProfile]
    private var host: Stage6PlanningHost { ride.planning.host }
    @State private var routing = false
    @State private var selectedTemplate: UUID?
    @State private var starting = false
    @State private var startError: String?
    private var session: TripPlanning { ride.planning }
    private var locked: Bool { ride.data.moving || session.recalculate == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: S.sm) {
            HStack {
                Text("Trip planner").font(F.reading)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").gloveTapTarget()
                }.accessibilityLabel("Close planner")
            }.padding(.horizontal, S.lg)
            List {
                Section {
                    templates.listRowBackground(P.canvas)
                } header: { heading("Saved trip templates") }
                if let result = session.result {
                    if let entry = (ride.copilot.entries + [ride.copilot.accepted].compactMap { $0 })
                        .first(where: { $0.message.itinerary?.id == result.plan.id }),
                       ride.data.departure?.id == result.plan.id, session.start != nil {
                        Section {
                            Button {
                                if ride.copilot.perform(.start, entry: entry, ride: ride) { dismiss() }
                            } label: {
                                Label("Start Route", systemImage: "location.fill").gloveTapTarget()
                            }
                            if let error = ride.copilot.actionError {
                                Text(error).foregroundStyle(P.caution)
                            }
                        }.listRowBackground(P.surface1)
                    }
                    if !result.plan.visits.isEmpty {
                        Button { start(result.plan.visits.map(\.stop)) } label: {
                            Label(starting ? "Finding route…" : "Start route", systemImage: "location.fill").gloveTapTarget()
                        }
                        .disabled(starting || !ride.showPosition || session.startCycling == nil || ride.guidanceID != nil)
                        .listRowBackground(P.surface1)
                        if let startError {
                            Text(startError).foregroundStyle(P.caution).listRowBackground(P.surface1)
                        }
                        Button { routing = true } label: {
                            Label("Preview cycling directions", systemImage: "bicycle").gloveTapTarget()
                        }.listRowBackground(P.surface1)
                    }
                    Section {
                        ForEach(result.plan.visits) { visit in
                            stop(visit, dwell: result.maximumDwell[visit.id])
                                .moveDisabled(locked || visit.stop.fixed)
                                .listRowBackground(P.surface1)
                                .listRowSeparatorTint(P.hairline)
                        }.onMove(perform: move)
                    } header: { heading("Stops") }
                    Section {
                        TelemetryReadout(reading: result.feasibility.minimumSoCPercent, font: F.detail) {
                            Text("Minimum charge · \(percent($0))")
                        }.listRowBackground(P.surface1)
                        ForEach(result.feasibility.relaxationProposals) { fix in
                            proposal(fix, gain: result.returnGains[fix.id])
                                .listRowBackground(P.surface1)
                        }
                    } header: { heading(verdict(result.feasibility.status)) }
                } else {
                    Button { routing = true } label: {
                        Label("Find a destination", systemImage: "magnifyingglass").gloveTapTarget()
                    }.listRowBackground(P.surface1)
                }
            }
            .scrollIndicators(.hidden)
            .listStyle(.insetGrouped).scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(.active))
        }
        .padding(.top, S.sm).background(P.canvas)
        .foregroundStyle(P.textPrimary).font(F.detail).monospacedDigit()
        .tint(P.powerDrawAccent)
        .presentationDetents([.large])
        .obsidianSheetChrome()
        .sheet(isPresented: $routing) {
            DestinationSearch(ride: ride, itinerary: session.result?.plan.visits.map(\.stop) ?? [])
        }
        .disabled(ride.data.moving)
        .onChange(of: ride.data.moving, initial: true) { _, moving in
            if moving { dismiss() }
        }
        .task {
            await host.launchIfNeeded(ride: ride, templates: templatesData, profile: profiles.first,
                                      apiKey: MapsConfiguration.key)
        }
        .onChange(of: templatesData) { _, updated in
            ride.planning.templates = updated
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).textCase(nil).font(F.pill).foregroundStyle(P.textSecondary)
    }

    @ViewBuilder private var templates: some View {
        if session.templates.isEmpty {
            Text("No saved trips").foregroundStyle(P.textSecondary)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: S.sm) {
                    ForEach(session.templates, id: \.id) { template in
                        Button {
                            guard !locked else { return }
                            selectedTemplate = template.id
                            session.recalculate?(.load(template))
                        } label: {
                            Text(template.name).padding(.horizontal, S.md).gloveTapTarget()
                                .foregroundStyle(selectedTemplate == template.id ? P.canvas : P.textPrimary)
                                .background(selectedTemplate == template.id ? P.powerDraw : P.surface2,
                                            in: M.capsule)
                        }.buttonStyle(.cockpitPress).disabled(locked)
                            .accessibilityAddTraits(selectedTemplate == template.id ? .isSelected : [])
                    }
                }
            }.cockpitHaptic(trigger: selectedTemplate)
        }
    }

    private func stop(_ visit: MultiStopPlan.Visit, dwell: ProvenancedValue<TimeInterval>?) -> some View {
        VStack(alignment: .leading, spacing: S.sm) {
            if visit.stop.fixed {
                Label(visit.stop.title, systemImage: "lock.fill")
                    .accessibilityHint("Fixed Datebook deadline")
            } else {
                Text(visit.stop.title)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: DesignSystem.Dashboard.mapHeight),
                                         alignment: .leading)], alignment: .leading, spacing: S.sm) {
                metric("Arrive", visit.arrival.map(clock))
                metric("Leave", visit.departure.map(clock))
                metric("Battery", visit.remainingSoCPercent.map(percent))
                metric("Stay up to", (dwell ?? .unavailable(reason: "No dwell limit")).map {
                    ($0 / 60).rounded(.down).formatted() + " min"
                })
            }
        }.padding(.vertical, S.sm)
    }

    private func metric(_ name: String, _ value: ProvenancedValue<String>) -> some View {
        VStack(alignment: .leading, spacing: S.xs) {
            Text("\(name) \(value.value ?? "—")").font(F.pill)
            ProvenancePill(source: value.provenance)
        }.accessibilityElement(children: .combine)
    }

    private func proposal(_ fix: RelaxationProposal, gain: ProvenancedValue<Double>?) -> some View {
        VStack(alignment: .leading, spacing: S.sm) {
            Text(fix.reason)
            if let gain {
                TelemetryReadout(reading: gain, font: F.detail, tint: P.regen) {
                    Text("\($0.formatted(.number.sign(strategy: .always())))% return battery")
                }
            }
            Button {
                guard !locked else { return }
                session.recalculate?(.apply(fix))
            } label: {
                Text("Apply").foregroundStyle(P.canvas).padding(.horizontal, S.lg)
                    .gloveTapTarget().background(P.powerDraw, in: M.capsule)
            }.buttonStyle(.cockpitPress).disabled(locked)
        }.padding(.vertical, S.sm)
    }

    private func move(from indices: IndexSet, to destination: Int) {
        guard !locked, let visits = session.result?.plan.visits,
              indices.allSatisfy({ visits.indices.contains($0) && !visits[$0].stop.fixed }),
              (0...visits.count).contains(destination) else { return }
        var ordered = visits.map(\.stop)
        ordered.move(fromOffsets: indices, toOffset: destination)
        var flexible = ordered.filter { !$0.fixed }.makeIterator()
        let updated = visits.map { $0.stop.fixed ? $0.stop : (flexible.next() ?? $0.stop) }
        selectedTemplate = nil
        session.reorder(updated)
    }

    private func verdict(_ status: FeasibilityResult.Status) -> String {
        switch status {
        case .feasible: "This plan works"
        case .infeasible: "This plan doesn’t fit"
        case .undetermined: "Not enough information to check"
        }
    }

    private func start(_ stops: [StopNode]) {
        guard !starting, !ride.data.moving, ride.showPosition, let here = ride.camera.live?.target,
              let begin = session.startCycling else { return }
        starting = true
        startError = nil
        Task {
            defer { starting = false }
            guard let legs = try? await DestinationSearchProvider.stages(for: stops, from: here) else {
                startError = "Couldn’t find a cycling route for every stop."
                return
            }
            guard !ride.data.moving else { return }
            startError = begin(here, legs)
            if startError == nil { dismiss() }
        }
    }

    private func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    private func percent(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0))) + "%"
    }
}

private extension StopNode {
    var fixed: Bool {
        if case .fixedDeadline = timing { return true }
        return false
    }
}

#if DEBUG
#Preview("Texas A&M · Monday classes") {
    MultiStopPlannerSheet(ride: CampusPlanningPreview.makeRide())
}
#endif
