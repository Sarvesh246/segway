import SwiftUI

enum DesignSystem {
    enum Palette {
        private static func rgb(_ code: UInt32) -> Color {
            Color(
                .sRGB,
                red: Double((code >> 16) & 255) / 255,
                green: Double((code >> 8) & 255) / 255,
                blue: Double(code & 255) / 255
            )
        }

        static func underglow(_ rgb: RGBUnderglow) -> Color {
            self.rgb(UInt32(rgb.red) << 16 | UInt32(rgb.green) << 8 | UInt32(rgb.blue))
        }

        static let canvas = rgb(0x090A0D)
        // Elevated cards with crisp 1pt hairlines over the unified canvas.
        static let surface1 = rgb(0x12141A)
        static let surface2 = rgb(0x2D2D31)
        // Fork highlight blended to match the matte frame edge over surface1.
        static let hairline = rgb(0x707075).opacity(0.40)

        static let textPrimary = rgb(0xF4F6FA)
        static let textSecondary = rgb(0x9AA1B2)
        static let textTertiary = rgb(0x636A7B)

        static let powerDraw = rgb(0xE8F1FF)
        static let powerDrawAccent = rgb(0x60A5FA)
        static let regen = rgb(0x34D399)
        static let caution = rgb(0xF59E0B) // Includes grades above 12%.
        static let critical = rgb(0xEF4444) // Includes reserve breaches.
        static let stale = rgb(0x7C8496)
        static let staleText = rgb(0x949599)
    }

    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    enum Metrics {
        static let hairlineWidth: CGFloat = 1
        static let minimumTouchTarget: CGFloat = 56
        static let controlRadius: CGFloat = 12
        static let cardRadius: CGFloat = 20
        static let capsule = Capsule()
    }

    enum Dashboard {
        static let compactWidth: CGFloat = 360
        static let scooterHeight = Metrics.minimumTouchTarget * 4
        static let edgeZone = Spacing.xxl
        static let heroHeight = Metrics.minimumTouchTarget * 3
        static let mapHeight = Metrics.minimumTouchTarget * 2
        static let reachFill = Palette.powerDrawAccent.opacity(0.12)
        static let transparent = Color.clear
        static let routeWidth = Spacing.xs + Metrics.hairlineWidth
        static let edgeWidth = Metrics.hairlineWidth * 2
        static let dashMeters: [NSNumber] = [12, 8]
    }

    enum MapStyle {
        static let zoom: Float = 14
        static let cardFraction: CGFloat = 0.68
    }

    enum Motion {
        static let disclosure = Animation.smooth(duration: 0.24)
        static let navigation = Animation.smooth(duration: 0.30)
        static let snappy = Animation.snappy(duration: 0.25)
        static let numeric = Animation.snappy(duration: 0.2)
    }

    enum HUD {
        static let guidanceFit: CGFloat = 0.82
        static let stripFraction: CGFloat = 0.35
        static let tilt: Double = 50
        static let compactSpeed = Font.system(size: 72, weight: .bold).monospacedDigit()
        static let speed = Font.system(size: 112, weight: .bold).monospacedDigit()
        static let fit: CGFloat = 0.45
        static let gaugeLimitWatts = 1_000.0 // Display scale only.
        static let centerWidth = Metrics.hairlineWidth * 2
        static let arcFraction: CGFloat = 0.75
        static let speedScaleMPH = 25.0 // Dial scale only. The numeric reading is never capped.
    }

    enum Typography {
        static let instrument = Font.system(.largeTitle, weight: .semibold).monospacedDigit()
        static let reading = Font.system(.title2, weight: .medium).monospacedDigit()
        static let detail = Font.system(.subheadline, weight: .medium).monospacedDigit()
        static let pill = Font.system(.caption, weight: .medium).monospacedDigit()
    }

    enum Haptics {
        static let selection = SensoryFeedback.selection
        static let confirmation = SensoryFeedback.impact(weight: .light, intensity: 0.5)
        static let impact = SensoryFeedback.impact(weight: .medium)
        static let success = SensoryFeedback.success
        static let warning = SensoryFeedback.warning
        static let error = SensoryFeedback.error
    }
}

extension DataProvenance {
    var label: String {
        switch self {
        case .measured: return "Live"
        case .estimated: return "Estimated"
        case .stale(let date):
            return "Last Known · " + date.formatted(date: .abbreviated, time: .shortened)
        case .unavailable: return "Unavailable"
        }
    }

    func relativeStaleLabel(now: Date = .now) -> String {
        guard case .stale(let date) = self else { return label }
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "Last seen just now" }
        if seconds < 3_600 { return "Last seen \(Int(seconds / 60))m ago" }
        if seconds < 86_400 { return "Last seen \(Int(seconds / 3_600))h ago" }
        return "Last seen " + date.formatted(date: .abbreviated, time: .shortened)
    }

    var shouldDisplayPill: Bool {
        switch self {
        case .measured, .unavailable: return false
        case .estimated, .stale: return true
        }
    }

    var tint: Color {
        switch self {
        case .measured: return DesignSystem.Palette.textPrimary
        case .estimated, .unavailable: return DesignSystem.Palette.textSecondary
        case .stale: return DesignSystem.Palette.staleText
        }
    }
}

extension View {
    func cockpitCard() -> some View {
        let shape = RoundedRectangle(
            cornerRadius: DesignSystem.Metrics.cardRadius,
            style: .continuous
        )
        return padding(DesignSystem.Spacing.lg)
            .background(DesignSystem.Palette.surface1, in: shape)
            .overlay {
                shape.strokeBorder(
                    DesignSystem.Palette.hairline,
                    lineWidth: DesignSystem.Metrics.hairlineWidth
                )
                .allowsHitTesting(false)
            }
    }

    func featheredEdges() -> some View {
        let clear = DesignSystem.Dashboard.transparent
        let solid = DesignSystem.Palette.textPrimary
        let stops: [Gradient.Stop] = [
            .init(color: clear, location: 0.0), .init(color: solid, location: 0.14),
            .init(color: solid, location: 0.86), .init(color: clear, location: 1.0)
        ]
        return mask {
            Rectangle().fill(.linearGradient(stops: stops, startPoint: .top, endPoint: .bottom))
                .mask { Rectangle().fill(.linearGradient(stops: stops, startPoint: .leading, endPoint: .trailing)) }
        }
    }

    /// Apply inside a button label so the entire expanded frame accepts taps.
    func gloveTapTarget() -> some View {
        frame(
            minWidth: DesignSystem.Metrics.minimumTouchTarget,
            minHeight: DesignSystem.Metrics.minimumTouchTarget
        )
        .contentShape(Rectangle())
    }

    func telemetryFont(_ font: Font = DesignSystem.Typography.reading) -> some View {
        self.font(font.monospacedDigit())
    }

    func provenancePill<Value: Sendable>(for reading: ProvenancedValue<Value>) -> some View {
        provenancePill(for: reading.provenance)
    }

    func provenancePill(for source: DataProvenance) -> some View {
        Group {
            if source.shouldDisplayPill {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DesignSystem.Spacing.sm) {
                        self
                        ProvenancePill(source: source)
                    }
                    VStack(alignment: .leading, spacing: DesignSystem.Spacing.xs) {
                        self
                        ProvenancePill(source: source)
                    }
                }
            } else {
                self
            }
        }
        .monospacedDigit()
    }

    func obsidianSheetChrome(background: Color = DesignSystem.Palette.canvas) -> some View {
        preferredColorScheme(.dark)
            .presentationBackground(background)
            .presentationDragIndicator(.visible)
    }

    /// Trigger on deliberate interactions only, never on incoming samples.
    func cockpitHaptic<Trigger: Equatable>(
        _ feedback: SensoryFeedback = DesignSystem.Haptics.selection,
        trigger: Trigger
    ) -> some View {
        sensoryFeedback(feedback, trigger: trigger)
    }
}

struct ProvenancePill: View {
    let source: DataProvenance

    var body: some View {
        if source.shouldDisplayPill {
            // Re-evaluate so "just now" ages while the screen stays open.
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(source.isStale ? source.relativeStaleLabel(now: context.date) : source.label)
            }
                .font(DesignSystem.Typography.pill)
                .foregroundStyle(source.tint)
                .padding(.horizontal, DesignSystem.Spacing.sm)
                .padding(.vertical, DesignSystem.Spacing.xs)
                .background(DesignSystem.Palette.surface2, in: DesignSystem.Metrics.capsule)
        }
    }
}

/// Keeps the displayed value and its quiet provenance hint tied to the same sample.
struct TelemetryReadout<Value: Sendable>: View {
    let reading: ProvenancedValue<Value>
    var font: Font = DesignSystem.Typography.reading
    var tint: Color = DesignSystem.Palette.textPrimary
    let format: (Value) -> Text

    var body: some View {
        content
            .telemetryFont(font)
            .provenancePill(for: reading)
            .accessibilityElement(children: .combine)
            .accessibilityValue(reading.provenance.label)
    }

    @ViewBuilder private var content: some View {
        if let value = reading.value {
            format(value).foregroundStyle(reading.provenance.isStale ? DesignSystem.Palette.staleText : tint)
        } else {
            Text("—").foregroundStyle(DesignSystem.Palette.textSecondary)
        }
    }
}

extension DataProvenance {
    var isStale: Bool {
        if case .stale = self { return true }
        return false
    }
}
