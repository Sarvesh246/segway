import SwiftUI

/// One set of parts for every settings screen: a quiet heading, a card of even rows with inset
/// hairlines, and compact buttons. Type never drops below footnote.
enum SettingsStyle {
    static let title = Font.system(.body, weight: .medium)
    static let detail = Font.system(.footnote)
    static let heading = Font.system(.subheadline, weight: .semibold)
    static let button = Font.system(.subheadline, weight: .semibold)
    static let rowHeight: CGFloat = 52
    static let iconSize: CGFloat = 30
    static let controlHeight: CGFloat = 44
}

struct SettingsSection<Content: View>: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    let title: String
    let footer: String?
    let content: Content

    init(_ title: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: S.sm) {
            Text(title).font(SettingsStyle.heading).foregroundStyle(P.textSecondary)
                .padding(.horizontal, S.lg)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(rows) { row in
                        if row.id != rows.first?.id {
                            Rectangle().fill(P.hairline.opacity(0.6))
                                .frame(height: DesignSystem.Metrics.hairlineWidth)
                                .padding(.leading, S.lg)
                        }
                        row.padding(.horizontal, S.lg).padding(.vertical, S.sm)
                            .frame(maxWidth: .infinity, minHeight: SettingsStyle.rowHeight, alignment: .leading)
                    }
                }
            }
            .cardSurface()
            if let footer {
                Text(footer).font(SettingsStyle.detail).foregroundStyle(P.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, S.lg)
            }
        }
    }
}

/// Icon, words, and whatever control belongs on the right.
struct SettingsRow<Trailing: View>: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    let icon: String
    let title: String
    var subtitle: String?
    var tint: Color
    var trailing: Trailing

    init(_ icon: String, _ title: String, subtitle: String? = nil, tint: Color = DesignSystem.Palette.textPrimary,
         @ViewBuilder trailing: () -> Trailing) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.tint = tint
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: S.md) {
            Image(systemName: icon).font(SettingsStyle.button).foregroundStyle(tint)
                .frame(width: SettingsStyle.iconSize, height: SettingsStyle.iconSize)
                .background(P.surface2.opacity(0.7), in: RoundedRectangle(cornerRadius: S.sm, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(SettingsStyle.title).foregroundStyle(tint)
                if let subtitle {
                    Text(subtitle).font(SettingsStyle.detail).foregroundStyle(P.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: S.sm)
            trailing
        }
    }
}

struct SettingsToggle: View {
    let icon: String
    let title: String
    var subtitle: String?
    @Binding var isOn: Bool

    var body: some View {
        SettingsRow(icon, title, subtitle: subtitle) {
            Toggle(title, isOn: $isOn).labelsHidden().tint(DesignSystem.Palette.regen)
        }
    }
}

/// A whole row that does one thing.
struct SettingsAction: View {
    private typealias P = DesignSystem.Palette
    let icon: String
    let title: String
    var subtitle: String?
    var value: String?
    var tint: Color = DesignSystem.Palette.textPrimary
    var chevron = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            SettingsRow(icon, title, subtitle: subtitle, tint: tint) {
                if let value {
                    Text(value).font(SettingsStyle.title).foregroundStyle(P.textSecondary).lineLimit(1)
                }
                if chevron {
                    Image(systemName: "chevron.right").font(SettingsStyle.detail).foregroundStyle(P.textTertiary)
                }
            }
            .contentShape(Rectangle())
        }
    }
}

/// A labelled segmented choice, stacked so long options keep their full width.
struct SettingsChoice<Choice: View>: View {
    private typealias S = DesignSystem.Spacing
    let title: String?
    let choice: Choice

    init(_ title: String? = nil, @ViewBuilder choice: () -> Choice) {
        self.title = title
        self.choice = choice()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: S.sm) {
            if let title { Text(title).font(SettingsStyle.title) }
            choice.pickerStyle(.segmented)
        }
        .padding(.vertical, S.xs)
    }
}

/// Short button with modest padding, for the few places a row isn't enough.
struct SettingsButtonLabel: View {
    enum Kind { case primary, secondary }
    private typealias P = DesignSystem.Palette
    let title: String
    var icon: String?
    var kind = Kind.secondary
    var fill = true

    var body: some View {
        HStack(spacing: DesignSystem.Spacing.sm) {
            if let icon { Image(systemName: icon) }
            Text(title).lineLimit(1).minimumScaleFactor(0.85)
        }
        .font(SettingsStyle.button)
        .padding(.horizontal, DesignSystem.Spacing.lg)
        .frame(maxWidth: fill ? .infinity : nil, minHeight: SettingsStyle.controlHeight)
        .foregroundStyle(kind == .primary ? P.canvas : P.textPrimary)
        .background(kind == .primary ? P.powerDraw : P.surface2, in: DesignSystem.Metrics.capsule)
        .contentShape(DesignSystem.Metrics.capsule)
    }
}

/// Text entry that looks like it belongs in a row.
struct SettingsSecureField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        SecureField(prompt, text: $text)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .privacySensitive()
            .font(SettingsStyle.title)
            .padding(.horizontal, DesignSystem.Spacing.md)
            .frame(minHeight: SettingsStyle.controlHeight)
            .background(DesignSystem.Palette.canvas,
                        in: RoundedRectangle(cornerRadius: DesignSystem.Metrics.controlRadius, style: .continuous))
    }
}
