import SwiftUI

struct GeofenceManagerSheet: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    let anchorCoordinate: GeoCoordinate?
    var moving: Bool = false
    @State private var store = CampusGeofenceStore.shared
    @State private var name = ""
    @State private var kind: CampusGeofenceZone.Kind = .dismount
    @State private var radiusMeters: Double = 45
    @State private var dropTick = 0

    private var hasValidLocation: Bool { anchorCoordinate?.isValid == true }

    var body: some View {
        DrawerLayout(title: "Campus Geofences", moving: moving) {
            Section {
                VStack(alignment: .leading, spacing: S.sm) {
                    TextField("Zone name (e.g. MSC Plaza Construction)", text: $name)
                        .font(F.detail)
                        .padding(.horizontal, S.md)
                        .frame(minHeight: SettingsStyle.controlHeight)
                        .background(P.canvas, in: RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: M.controlRadius, style: .continuous)
                                .strokeBorder(P.hairline, lineWidth: M.hairlineWidth)
                        )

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
                                .foregroundStyle(P.powerDrawAccent)
                        }
                    }

                    Button {
                        guard let coord = anchorCoordinate, coord.isValid else { return }
                        store.addZone(name: name, kind: kind, at: coord, radiusMeters: radiusMeters)
                        name = ""
                        dropTick += 1
                    } label: {
                        Label("Drop \(kind.rawValue) Zone Here", systemImage: "mappin.circle.fill")
                            .font(F.detail.bold())
                            .frame(maxWidth: .infinity)
                            .gloveTapTarget()
                            .foregroundStyle(hasValidLocation ? P.canvas : P.textSecondary)
                            .background(hasValidLocation ? P.powerDraw : P.surface2, in: M.capsule)
                    }
                    .buttonStyle(.cockpitPress)
                    .disabled(!hasValidLocation)

                    if !hasValidLocation {
                        Text("Waiting for a current GPS fix before dropping a zone.")
                            .drawerNote()
                    }
                }
                .padding(.vertical, S.xs)
            } header: {
                Text("Drop Zone at Current Position")
            }
            .drawerRows()

            Section {
                if store.zones.isEmpty {
                    ObsidianEmptyState(
                        icon: "mappin.slash",
                        title: "No campus zones yet",
                        subtitle: "Dropped zones warn you on approach in Cockpit and bias routing around construction or dismount corridors."
                    )
                } else {
                    ForEach(store.zones) { zone in
                        zoneRow(zone)
                    }
                    .onDelete { offsets in
                        for idx in offsets where store.zones.indices.contains(idx) {
                            store.removeZone(id: store.zones[idx].id)
                        }
                    }
                }
            } header: {
                Text("Active Campus Zones (\(store.zones.count))")
            } footer: {
                if !store.zones.isEmpty {
                    Text("Swipe left on a zone to remove it. Toggle on to avoid it during routing.")
                        .drawerNote()
                }
            }
            .drawerRows()
        }
        .cockpitHaptic(DesignSystem.Haptics.success, trigger: dropTick)
    }

    private func zoneRow(_ zone: CampusGeofenceZone) -> some View {
        let accent = zone.kind == .construction ? P.critical : P.caution
        return HStack(spacing: S.md) {
            VStack(alignment: .leading, spacing: S.xs) {
                Text(zone.name)
                    .font(F.detail.bold())
                    .foregroundStyle(P.textPrimary)
                HStack(spacing: S.xs) {
                    Text(zone.kind.rawValue)
                        .font(F.pill)
                        .foregroundStyle(accent)
                        .padding(.horizontal, S.sm)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.16), in: M.capsule)
                    Text("\(Int(zone.radiusMeters))m radius")
                        .font(F.pill)
                        .foregroundStyle(P.textSecondary)
                }
            }
            Spacer(minLength: S.sm)
            Toggle("Avoid \(zone.name)", isOn: Binding(
                get: { zone.avoidInRouting },
                set: { _ in store.toggleAvoid(id: zone.id) }
            ))
            .labelsHidden()
            .tint(P.regen)
        }
        .padding(.vertical, S.xs)
    }
}
