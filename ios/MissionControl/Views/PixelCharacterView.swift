import SwiftUI

struct PixelCharacterView: View {
    let look: PixelCharacterLook
    var size: CGSize = CGSize(width: 78, height: 96)

    var body: some View {
        Canvas { context, canvasSize in
            let cellWidth = canvasSize.width / 12
            let cellHeight = canvasSize.height / 16

            func pixel(_ x: Int, _ y: Int, _ color: UInt32, width: Int = 1, height: Int = 1) {
                let rect = CGRect(
                    x: CGFloat(x) * cellWidth,
                    y: CGFloat(y) * cellHeight,
                    width: CGFloat(width) * cellWidth,
                    height: CGFloat(height) * cellHeight)
                context.fill(Path(rect), with: .color(Color(rgb: color)))
            }

            // Legs, arms, torso, and face use square cells so each avatar
            // remains legible at both phone and tablet sizes.
            pixel(3, 11, 0x2d2d3d, width: 2, height: 4)
            pixel(7, 11, 0x2d2d3d, width: 2, height: 4)
            pixel(2, 7, look.shirt, width: 1, height: 4)
            let rightArmColor = look.splitOrientation == .vertical
                ? (look.secondaryShirt ?? look.shirt)
                : look.shirt
            pixel(9, 7, rightArmColor, width: 1, height: 4)
            if let secondary = look.secondaryShirt {
                if look.splitOrientation == .vertical {
                    pixel(3, 6, look.shirt, width: 3, height: 5)
                    pixel(6, 6, secondary, width: 3, height: 5)
                } else {
                    pixel(3, 6, look.shirt, width: 6, height: 2)
                    pixel(3, 8, secondary, width: 6, height: 3)
                }
            } else {
                pixel(3, 6, look.shirt, width: 6, height: 5)
            }
            pixel(3, 2, look.skin, width: 6, height: 4)

            if let hair = look.hair {
                pixel(3, 1, hair, width: 6, height: 1)
                pixel(2, 2, hair, width: 1, height: 3)
                pixel(9, 2, hair, width: 1, height: 3)
            }

            switch look.feature {
            case .standard:
                break
            case .helmet:
                if let color = look.featureColor {
                    pixel(2, 1, color, width: 8, height: 2)
                    pixel(3, 3, color, width: 1, height: 1)
                    pixel(8, 3, color, width: 1, height: 1)
                }
            case .whiteStreak:
                if let color = look.featureColor {
                    pixel(5, 1, color, width: 2, height: 2)
                }
            case .visor:
                if let color = look.featureColor {
                    pixel(3, 3, color, width: 6, height: 1)
                }
                if let highlight = look.highlightColor {
                    pixel(4, 3, highlight, width: 2, height: 1)
                }
            case .horns:
                if let color = look.featureColor {
                    pixel(2, 0, color, width: 2, height: 2)
                    pixel(8, 0, color, width: 2, height: 2)
                }
            case .eyepatch:
                if let color = look.featureColor {
                    pixel(6, 3, color, width: 2, height: 1)
                    pixel(7, 3, color, width: 1, height: 2)
                }
            }

            let glyphWidth = look.glyphRows.map(\.count).max() ?? 0
            let startX = max(3, (12 - glyphWidth) / 2)
            if let outline = look.glyphOutlineColor {
                for (rowIndex, row) in look.glyphRows.enumerated() {
                    for (columnIndex, glyph) in row.enumerated() where look.glyphColors[String(glyph)] != nil {
                        for dy in -1...1 {
                            for dx in -1...1 {
                                pixel(startX + columnIndex + dx, 6 + rowIndex + dy, outline)
                            }
                        }
                    }
                }
            }
            for (rowIndex, row) in look.glyphRows.enumerated() {
                for (columnIndex, glyph) in row.enumerated() {
                    guard let color = look.glyphColors[String(glyph)] else { continue }
                    pixel(startX + columnIndex, 6 + rowIndex, color)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}
