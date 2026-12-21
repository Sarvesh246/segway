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
    @AppStorage("controls.metric") private var isMetric = false
    @State private var samples: [RideReplaySample] = []
    @State private var metric: Metric = .speed
    @State private var selectedIndex: Int = 0
    @State private var gpxURL: URL?
    @State private var renderedCard: Image?

    private var distanceFactor: Double { isMetric ? 1.609344 : 1.0 }
    private var distanceUnit: String { isMetric ? "km" : "mi" }
    private var speedUnit: String { isMetric ? "km/h" : "mph" }
    private var efficiencyUnit: String { isMetric ? "Wh/km" : "Wh/mi" }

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
                        .cardSurface()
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

                        VStack(alignment: .leading, spacing: S.xs) {
                            HStack {
                                Text("Scrub timeline")
                                    .font(F.pill)
                                    .foregroundStyle(P.textSecondary)
                                Spacer()
                                if let s = activeSample, let total = samples.last?.elapsedSeconds {
                                    Text("\(formatTime(s.elapsedSeconds)) / \(formatTime(total))")
                                        .font(F.pill)
                                        .foregroundStyle(P.textSecondary)
                                }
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
                        .padding(S.md)
                        .cardSurface(M.controlRadius)
                    }

                    exportControls
                }
                .padding(S.lg)
            }
            .scrollIndicators(.hidden)
            .background(P.canvas.ignoresSafeArea())
            .foregroundStyle(P.textPrimary)
            .font(F.detail)
            .monospacedDigit()
            .buttonStyle(.cockpitPress)
            .navigationTitle("Ride Telemetry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(P.powerDrawAccent)
        .obsidianSheetChrome()
        .onAppear {
            samples = TripReplayCodec.loadSamples(for: tripID)
            if !samples.isEmpty {
                gpxURL = TripReplayCodec.writeTempGPX(tripID: tripID, tripName: title, samples: samples)
            }
            renderShareCard()
        }
    }

    private var rideCardPreview: some View {
        VStack(alignment: .leading, spacing: S.md) {
            HStack {
                Text("SEGWAY + RIDE CARD")
                    .font(F.pill.bold())
                    .foregroundStyle(P.powerDrawAccent)
                Spacer()
                Text(startedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(F.pill)
                    .foregroundStyle(P.textSecondary)
            }
            Text(title)
                .font(F.reading.bold())
                .foregroundStyle(P.textPrimary)
            HStack(spacing: S.md) {
                statBlock("Distance", distanceMiles.map {
                    "\(($0 * distanceFactor).formatted(.number.precision(.fractionLength(2)))) \(distanceUnit)"
                } ?? "—")
                statBlock("Energy", energyWh.map { "\(Int($0.rounded())) Wh" } ?? "—")
                let whUnit: String = {
                    guard let d = distanceMiles, let e = energyWh, d > 0.05 else { return "—" }
                    let val = isMetric ? (e / d) / 1.609344 : (e / d)
                    return "\(val.formatted(.number.precision(.fractionLength(1)))) \(efficiencyUnit)"
                }()
                statBlock("Efficiency", whUnit)
            }
        }
        .cockpitCard()
    }

    private var telemetryChart: some View {
        VStack(alignment: .leading, spacing: S.xs) {
            Text(chartAxisLabel)
                .font(F.pill)
                .foregroundStyle(P.textSecondary)
            Chart(samples) { sample in
                LineMark(
                    x: .value("Time", sample.elapsedSeconds),
                    y: .value(metric.rawValue, value(for: sample))
                )
                .foregroundStyle(P.powerDrawAccent)
                .interpolationMethod(.catmullRom)

                if let active = activeSample, active.id == sample.id {
                    RuleMark(x: .value("Time", active.elapsedSeconds))
                        .foregroundStyle(P.regen.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    PointMark(
                        x: .value("Time", sample.elapsedSeconds),
                        y: .value(metric.rawValue, value(for: sample))
                    )
                    .foregroundStyle(P.regen)
                    .symbolSize(64)
                }
            }
            .drawerPlot(height: 180)
        }
        .cockpitCard()
    }

    private var chartAxisLabel: String {
        switch metric {
        case .speed: "Speed (\(speedUnit))"
        case .watts: "Power (W)"
        case .voltage: "Battery Voltage (V)"
        }
    }

    private func scrubberReadout(_ s: RideReplaySample) -> some View {
        let speed = s.speedMPH * distanceFactor
        return HStack(spacing: S.sm) {
            statBlock("Speed", "\(speed.formatted(.number.precision(.fractionLength(1)))) \(speedUnit)")
            statBlock("Power", "\(Int(s.powerWatts.rounded())) W")
            statBlock("Pack", "\(s.voltageVolts.formatted(.number.precision(.fractionLength(1)))) V")
            statBlock("Time", formatTime(s.elapsedSeconds))
        }
        .padding(S.md)
        .cardSurface()
    }

    private var exportControls: some View {
        HStack(spacing: S.md) {
            if let gpxURL {
                ShareLink(item: gpxURL) {
                    Label("Export GPX", systemImage: "square.and.arrow.up")
                        .font(F.detail)
                        .frame(maxWidth: .infinity)
                        .gloveTapTarget()
                        .foregroundStyle(P.textPrimary)
                        .background(P.surface2, in: M.capsule)
                        .overlay(M.capsule.strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
                }
            }
            if let renderedCard {
                ShareLink(item: renderedCard, preview: SharePreview(title, image: renderedCard)) {
                    Label("Share Card", systemImage: "photo")
                        .font(F.detail.bold())
                        .frame(maxWidth: .infinity)
                        .gloveTapTarget()
                        .foregroundStyle(P.canvas)
                        .background(P.powerDraw, in: M.capsule)
                }
            }
        }
    }

    private func statBlock(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(F.pill)
                .foregroundStyle(P.textSecondary)
                .lineLimit(1)
            Text(value)
                .font(F.detail.bold())
                .foregroundStyle(P.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func value(for sample: RideReplaySample) -> Double {
        switch metric {
        case .speed: sample.speedMPH * distanceFactor
        case .watts: sample.powerWatts
        case .voltage: sample.voltageVolts
        }
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        return mins > 0 ? "\(mins)m \(secs)s" : "\(secs)s"
    }

    private func renderShareCard() {
        let renderer = ImageRenderer(content: rideCardPreview.frame(width: 360).padding().background(P.canvas))
        renderer.scale = 2
        if let uiImage = renderer.uiImage {
            renderedCard = Image(uiImage: uiImage)
        }
    }
}
