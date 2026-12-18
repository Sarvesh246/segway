import SwiftUI
import UIKit

extension RideMap {
    private typealias Spacing = DesignSystem.Spacing
    private typealias Palette = DesignSystem.Palette

    // Render once into original-color bitmaps. Native map overlays can retint
    // symbol-backed images after the SwiftUI view has already supplied a palette.
    static let riderIcon = marker(diameter: Spacing.xl, fill: Palette.powerDrawAccent,
                                  border: Palette.textPrimary, symbol: nil)
    static let rackIcon = marker(diameter: Spacing.xxl, fill: Palette.regen,
                                 border: Palette.canvas, symbol: "bicycle")
    static let destinationIcon = marker(diameter: Spacing.xxl, fill: Palette.powerDraw,
                                        border: Palette.canvas, symbol: "mappin")

    private static func marker(diameter: CGFloat, fill: Color, border: Color, symbol: String?) -> UIImage {
        let size = CGSize(width: diameter, height: diameter)
        let rect = CGRect(origin: .zero, size: size)
        let rim = DesignSystem.Dashboard.edgeWidth
        return UIGraphicsImageRenderer(size: size).image { renderer in
            let context = renderer.cgContext
            context.setFillColor(UIColor(border).cgColor)
            context.fillEllipse(in: rect)
            context.setFillColor(UIColor(fill).cgColor)
            context.fillEllipse(in: rect.insetBy(dx: rim, dy: rim))
            if let symbol {
                let config = UIImage.SymbolConfiguration(pointSize: Spacing.lg, weight: .semibold)
                guard let glyph = UIImage(systemName: symbol, withConfiguration: config)?
                    .withTintColor(UIColor(Palette.canvas), renderingMode: .alwaysOriginal) else { return }
                let scale = min(1, (diameter - Spacing.sm) / max(glyph.size.width, glyph.size.height))
                let w = glyph.size.width * scale
                let h = glyph.size.height * scale
                glyph.draw(in: CGRect(x: (diameter - w) / 2, y: (diameter - h) / 2, width: w, height: h))
            } else {
                context.setFillColor(UIColor(Palette.textPrimary).cgColor)
                context.fillEllipse(in: rect.insetBy(dx: Spacing.sm, dy: Spacing.sm))
            }
        }.withRenderingMode(.alwaysOriginal)
    }
}
