import SwiftUI

struct GeofenceManagerSheet: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing

    let anchorCoordinate: GeoCoordinate?
    @Environment(\.dismiss) private var dismiss
    @State private var store = CampusGeofenceStore.shared
    @State private var name = ""
    @State private var kind: CampusGeofenceZone.Kind = .dismount
    @State private var radiusMeters: Double = 45

    var body: some View {
        NavigationStack {
            List {
                Section("Drop Zone at Current Position") {
                    TextField("Zone name (e.g. MSC Plaza Construction)", text: $name)
                    Picker("Type", selection: $kind) {
                        ForEach(CampusGeofenceZone.Kind.allCases, id: \.self) { k in
                            Text(k.rawValue).tag(k)
                        }
                    }
                    .pickerStyle(.segmented)

                    Stepper(value: $radiusMeters, in: 20...180, step: 5) {
                        HStack {
                            Text("Radius")
                            Spacer()
                            Text("\(Int(radiusMeters)) m")
                                .monospacedDigit()
                                .foregroundStyle(P.textSecondary)
                        }
                    }

                    Button {
                        guard let coord = anchorCoordinate, coord.isValid else { return }
                        store.addZone(name: name, kind: kind, at: coord, radiusMeters: radiusMeters)
                        name = ""
                    } label: {
                        Label("Drop \(kind.rawValue) Zone Here", systemImage: "mappin.circle.fill")
                    }
                    .disabled(anchorCoordinate?.isValid != true)
                }

                Section("Active Campus Zones (\(store.zones.count))") {
                    if store.zones.isEmpty {
                        Text("No custom zones yet. Dropped zones warn you on approach in Cockpit and bias routing around construction or dismount corridors.")
                            .font(F.pill)
                            .foregroundStyle(P.textSecondary)
                    } else {
                        ForEach(store.zones) { zone in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(zone.name)
                                        .font(F.detail)
                                    Text("\(zone.kind.rawValue) · \(Int(zone.radiusMeters))m radius")
                                        .font(F.pill)
                                        .monospacedDigit()
                                        .foregroundStyle(P.textSecondary)
                                }
                                Spacer()
                                Toggle("Avoid", isOn: Binding(
                                    get: { zone.avoidInRouting },
                                    set: { _ in store.toggleAvoid(id: zone.id) }
                                ))
                                .labelsHidden()
                            }
                        }
                        .onDelete { offsets in
                            for idx in offsets where store.zones.indices.contains(idx) {
                                store.removeZone(id: store.zones[idx].id)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Campus Geofences")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
