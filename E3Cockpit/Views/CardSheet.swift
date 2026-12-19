import SwiftUI

/// The sheet shell shared with Settings and Controls: a scrolling stack of cards.
struct CardSheet<Content: View>: View {
    private typealias P = DesignSystem.Palette
    @Environment(\.dismiss) private var dismiss
    let title: String
    let moving: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignSystem.Spacing.lg) {
                    if !moving { content() }
                }
                .padding(DesignSystem.Spacing.lg)
            }
            .scrollIndicators(.hidden)
            .background(P.canvas.ignoresSafeArea())
            .font(DesignSystem.Typography.detail).monospacedDigit()
            .foregroundStyle(P.textPrimary)
            .buttonStyle(.cockpitPress)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
        .tint(P.powerDrawAccent)
        .obsidianSheetChrome()
        .onChange(of: moving, initial: true) { _, moving in
            if moving { dismiss() }
        }
    }
}

struct SheetCard<Content: View>: View {
    let title: String
    let icon: String
    @ViewBuilder var content: () -> Content

    init(_ title: String, icon: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DesignSystem.Spacing.md) {
            Label(title, systemImage: icon).font(DesignSystem.Typography.reading)
            content()
        }
        .cockpitCard()
    }
}
