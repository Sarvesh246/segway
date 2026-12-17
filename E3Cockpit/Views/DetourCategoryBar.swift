import SwiftUI

struct DetourCategoryBar: View {
    private typealias P = DesignSystem.Palette
    private typealias S = DesignSystem.Spacing
    private typealias F = DesignSystem.Typography
    private typealias M = DesignSystem.Metrics

    @Binding var selected: DetourCategory?
    let isLoading: Bool
    let error: String?
    let onSelect: (DetourCategory) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: S.xs) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: S.xs) {
                    ForEach(DetourCategory.allCases, id: \.self) { category in
                        let active = selected == category
                        Button {
                            selected = category
                            onSelect(category)
                        } label: {
                            Text(category.rawValue)
                                .font(F.pill)
                                .padding(.horizontal, S.md)
                                .frame(minHeight: M.minimumTouchTarget)
                                .foregroundStyle(active ? P.canvas : P.textPrimary)
                                .background(active ? P.powerDraw : P.surface2, in: M.capsule)
                        }
                        .buttonStyle(.plain)
                        .disabled(isLoading)
                    }
                }
            }
            if isLoading { ProgressView("Looking for stops…").font(F.pill) }
            if let error {
                Text(error).font(F.pill).foregroundStyle(P.caution)
            }
        }
        .padding(S.xs)
        .background(P.surface1, in: RoundedRectangle(cornerRadius: M.controlRadius))
        .overlay(RoundedRectangle(cornerRadius: M.controlRadius).strokeBorder(P.hairline, lineWidth: M.hairlineWidth))
    }
}
