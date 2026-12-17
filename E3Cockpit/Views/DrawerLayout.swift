import Charts
import SwiftUI

struct DrawerLayout<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let moving: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        NavigationStack {
            List {
                if !moving { content() }
            }
            .scrollIndicators(.hidden)
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(DesignSystem.Palette.canvas)
            .font(DesignSystem.Typography.detail).monospacedDigit()
            .foregroundStyle(DesignSystem.Palette.textPrimary)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(DesignSystem.Palette.powerDrawAccent)
        .preferredColorScheme(.dark)
        .presentationDragIndicator(.visible)
        .onChange(of: moving, initial: true) { _, moving in
            if moving { dismiss() }
        }
    }
}

extension View {
    func drawerRows() -> some View {
        listRowBackground(DesignSystem.Palette.surface1)
            .listRowSeparatorTint(DesignSystem.Palette.hairline)
    }

    func drawerNote() -> some View {
        font(DesignSystem.Typography.pill)
            .foregroundStyle(DesignSystem.Palette.textSecondary)
    }

    func drawerPlot(height: CGFloat = DesignSystem.Dashboard.heroHeight) -> some View {
        chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: DesignSystem.Metrics.hairlineWidth))
                    .foregroundStyle(DesignSystem.Palette.hairline)
                AxisValueLabel().font(DesignSystem.Typography.pill)
                    .foregroundStyle(DesignSystem.Palette.textSecondary)
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisValueLabel().font(DesignSystem.Typography.pill)
                    .foregroundStyle(DesignSystem.Palette.textSecondary)
            }
        }
        .chartLegend(.hidden)
        .frame(height: height)
        .monospacedDigit()
    }
}
