import Charts
import SwiftUI

struct RideReplaySheet: View {
    private typealias P = DesignSystem.Palette
    private typealias F = DesignSystem.Typography
    private typealias S = DesignSystem.Spacing
    private typealias M = DesignSystem.Metrics

    enum Metric: String, CaseIterable, Identifiable {
        case speed = "Speed"
        case watts = "Watts"
        case voltage = "Voltage"
        var id: String { rawValue }
    }

    let tripID: UUID
    let title: String
    let startedAt: Date
    let distanceMiles: Double?
    let energyWh: Double?

    @Environment(\.dismiss) private var dismiss
    @State private var samples: [RideReplaySample] = []
    @State private var metric: Metric = .speed
    @State private var selectedIndex: Int = 0
    @State private var gpxURL: URL?
    @State private var renderedCard: Image?

    private var activeSample: RideReplaySample? {
        guard !samples.isEmpty else { return nil }
        return samples[min(max(0, selectedIndex), samples.count - 1)]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: S.lg) {
                    rideCardPreview

                    if samples.isEmpty {
                        ObsidianEmptyState(
                            icon: "waveform.path.ecg",
                            title: "No telemetry trace saved",
                            subtitle: "Completed rides from v1.5.3 onward record full speed, power, and voltage telemetry for interactive scrubbing."
                        )
                    } else {
                        Picker("Metric", selection: $metric) {
                            ForEach(Metric.allCases) { m in
                                Text(m.rawValue).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)

                        telemetryChart

                        if let s = activeSample {
                            scrubberReadout(s)
                        }

                        Slider(
                            value: Binding(
                                get: { Double(selectedIndex) },
                                set: { selectedIndex = Int($0.rounded()) }
                            ),
                            in: 0...Double(max(1, samples.count - 1)),
                            step: 1
                        )
                        .tint(P.powerDrawAccent)
                    }

                    exportControls
                }
                .padding(S.lg)
            }
            .background(P.canvas.ignoresSafeArea())
            .navigationTitle("Ride Telemetry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onAppear {
            samples = TripReplayCodec.loadSamples(for: tripID)
            if !samples.isEmpty {
                gpxURL = TripReplayCodec.writeTempGPX(tripID: tripID, tripName: title, samples: samples)
            }
            renderShareCard()
        }
    }

    private var rideCardPreview: some View {
        VStack(alignment: .leading, spacing: S.sm) {
            HStack {
                Text("SEGWAY + RIDE CARD")
                    .font(F.pill)
                    .foregroundStyle(P.powerDrawAccent)
                Spacer()
                Text(startedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(F.pill)
                    .foregroundStyle(P.textSecondary)
            }
            Text(title)
                .font(F.reading)
                .foregroundStyle(P.textPrimary)
            HStack(spacing: S.lg) {
                statBlock("Distance", distanceMiles.map { String(format: "%.2f mi", $0) } ?? "—")
                statBlock("Energy", energyWh.map { String(format: "%.0f Wh", $0) } ?? "—")
                let whMi: String = {
                    guard let d = distanceMiles, let e = energyWh, d > 0.05 else { return "—" }
                    return String(format: "%.1f Wh/mi", e / d)
                }()
                statBlock("Efficiency", whMi)
            }
        }
        .padding(S.lg)
        .background(P.surface1, in: RoundedRectangle(cornerRadius: M.cardRadius))
    }

    private var telemetryChart: some View {
        Chart(samples) { sample in
            LineMark(
                x: .value("Time", sample.elapsedSeconds),
                y: .value(metric.rawValue, value(for: sample))
            )
            .foregroundStyle(P.powerDrawAccent)
            .interpolationMethod(.catmullRom)

            if let active = activeSample, active.id == sample.id {
                PointMark(
                    x: .value("Time", sample.elapsedSeconds),
                    y: .value(metric.rawValue, value(for: sample))
                )
                .foregroundStyle(P.regen)
                .symbolSize(64)
            }
        }
        .frame(height: 180)
        .padding(S.md)
        .background(P.surface1, in: RoundedRectangle(cornerRadius: M.cardRadius))
    }

    private func scrubberReadout(_ s: RideReplaySample) -> some View {
        HStack(spacing: S.md) {
            statBlock("Speed", String(format: "%.1f mph", s.speedMPH))
            statBlock("Power", String(format: "%.0f W", s.powerWatts))
            statBlock("Pack", String(format: "%.1f V", s.voltageVolts))
            statBlock("Time", "\(Int(s.elapsedSeconds))s")
        }
        .padding(S.md)
        .background(P.surface1, in: RoundedRectangle(cornerRadius: M.cardRadius))
    }

    private var exportControls: some View {
        HStack(spacing: S.md) {
            if let gpxURL {
                ShareLink(item: gpxURL) {
                    Label("Export GPX", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity, minHeight: M.minimumTouchTarget)
                }
                .buttonStyle(.bordered)
            }
            if let renderedCard {
                ShareLink(item: renderedCard, preview: SharePreview(title, image: renderedCard)) {
                    Label("Share Card", systemImage: "photo")
                        .frame(maxWidth: .infinity, minHeight: M.minimumTouchTarget)
                }
                .buttonStyle(.borderedProminent)
                .tint(P.powerDrawAccent)
            }
        }
    }

    private func statBlock(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(F.pill)
                .foregroundStyle(P.textSecondary)
            Text(value)
                .font(F.detail)
                .monospacedDigit()
                .foregroundStyle(P.textPrimary)
        }
    }

    private func value(for sample: RideReplaySample) -> Double {
        switch metric {
        case .speed: sample.speedMPH
        case .watts: sample.powerWatts
        case .voltage: sample.voltageVolts
        }
    }

    private func renderShareCard() {
        let renderer = ImageRenderer(content: rideCardPreview.frame(width: 360).padding().background(P.canvas))
        renderer.scale = 2
        if let uiImage = renderer.uiImage {
            renderedCard = Image(uiImage: uiImage)
        }
    }
}
