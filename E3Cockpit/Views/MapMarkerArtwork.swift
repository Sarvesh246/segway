import SwiftUI
import UIKit

extension RideMap {
    private typealias Spacing = DesignSystem.Spacing
    private typealias Palette = DesignSystem.Palette

    // Render once into original-color bitmaps. Native map overlays can retint
    // symbol-backed images after the SwiftUI view has already supplied a palette.
    static let riderIcon = marker(diameter: Spacing.xl, fill: Palette.powerDrawAccent,
                                  border: Palette.textPrimary, symbol: nil)
    /// Default view (medium zoom): compact enough to read exact rack placement.
    static let rackIcon = marker(diameter: 18, fill: Palette.regen,
                                 border: Palette.canvas, symbol: "bicycle", rim: 1.5)
    /// Close-up view (zoomed in): pinpoint marker so exact side of a building is clear.
    static let rackIconClose = marker(diameter: 14, fill: Palette.regen,
                                      border: Palette.canvas, symbol: "bicycle", rim: 1.5)
    /// Overview (zoomed out): slightly larger for scanability without dominating the map.
    static let rackIconOverview = marker(diameter: 22, fill: Palette.regen,
                                         border: Palette.canvas, symbol: "bicycle", rim: 2)
    static let destinationIcon = marker(diameter: Spacing.xl, fill: Palette.powerDraw,
                                        border: Palette.canvas, symbol: "mappin", rim: 2)

    enum RackTier: Equatable {
        case close, standard, overview

        init(googleZoom: Float) {
            if googleZoom >= 17 { self = .close }
            else if googleZoom >= 14.5 { self = .standard }
            else { self = .overview }
        }

        init(appleDistance: Double) {
            if appleDistance <= 400 { self = .close }
            else if appleDistance <= 2_000 { self = .standard }
            else { self = .overview }
        }

        var icon: UIImage {
            switch self {
            case .close: return RideMap.rackIconClose
            case .standard: return RideMap.rackIcon
            case .overview: return RideMap.rackIconOverview
            }
        }
    }

    private static func marker(
        diameter: CGFloat,
        fill: Color,
        border: Color,
        symbol: String?,
        rim: CGFloat = DesignSystem.Dashboard.edgeWidth
    ) -> UIImage {
        let size = CGSize(width: diameter, height: diameter)
        let rect = CGRect(origin: .zero, size: size)
        return UIGraphicsImageRenderer(size: size).image { renderer in
            let context = renderer.cgContext
            context.setFillColor(UIColor(border).cgColor)
            context.fillEllipse(in: rect)
            context.setFillColor(UIColor(fill).cgColor)
            context.fillEllipse(in: rect.insetBy(dx: rim, dy: rim))
            if let symbol {
                let inner = max(6, diameter - rim * 2 - 4)
                let config = UIImage.SymbolConfiguration(pointSize: inner, weight: .semibold)
                guard let glyph = UIImage(systemName: symbol, withConfiguration: config)?
                    .withTintColor(UIColor(Palette.canvas), renderingMode: .alwaysOriginal) else { return }
                let scale = min(1, inner / max(glyph.size.width, glyph.size.height))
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
