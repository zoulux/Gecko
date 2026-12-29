import AppKit
import CoreGraphics
import CoreText
import Foundation

public enum MagnifierRenderer {
    private static let monoFont: CTFont = CoreTextRenderer.monospacedSystemFont(size: 10.5, weight: .medium)
    private static let hintFont: CTFont = CoreTextRenderer.systemFont(size: 9.5, weight: .regular)
    private static let primaryTextCGColor: CGColor = NSColor.white.withAlphaComponent(0.92).cgColor
    private static let hintTextCGColor: CGColor = NSColor.white.withAlphaComponent(0.58).cgColor

    /// Draws Snipaste's 15x15 physical pixel loupe + coordinate/size & RGB/HEX readout near the cursor,
    /// automatically flipping quadrants near monitor edges.
    public static func draw(
        in ctx: CGContext,
        snapshot: DisplaySnapshot,
        cursorGlobalPoint: NSPoint,
        selectionGlobalRect: NSRect?,
        prefs: AppPreferences
    ) {
        let cfg = prefs.config
        let gridCount = 15 // 15x15 odd pixel grid
        let halfGrid = gridCount / 2
        let cellSize: CGFloat = 9.0
        let gridSide = CGFloat(gridCount) * cellSize // 135 pt
        let showHints = cfg.magnifierShowTips && cfg.showShortcutHints
        let infoHeight: CGFloat = showHints ? 64.0 : 46.0
        let cardWidth = gridSide
        let cardHeight = gridSide + infoHeight

        // Convert cursor global point into view-local coordinates (snapshot.screenFrame origin)
        let localCursor = CGPoint(
            x: cursorGlobalPoint.x - snapshot.screenFrame.minX,
            y: cursorGlobalPoint.y - snapshot.screenFrame.minY
        )
        let viewBounds = CGRect(origin: .zero, size: snapshot.screenFrame.size)

        let offset: CGFloat = 20.0
        var cardX = localCursor.x + offset
        var cardY = localCursor.y - cardHeight - offset

        if cardX + cardWidth > viewBounds.maxX - 8 {
            cardX = localCursor.x - cardWidth - offset
        }
        if cardY < viewBounds.minY + 8 {
            cardY = localCursor.y + offset
        }
        cardX = max(6, min(viewBounds.maxX - cardWidth - 6, round(cardX)))
        cardY = max(6, min(viewBounds.maxY - cardHeight - 6, round(cardY)))

        let cardRect = CGRect(x: cardX, y: cardY, width: cardWidth, height: cardHeight)
        let gridRect = CGRect(x: cardX, y: cardY + infoHeight, width: gridSide, height: gridSide)

        ctx.saveGState()
        defer { ctx.restoreGState() }

        // Card shadow & rounded background
        let roundedPath = CGPath(roundedRect: cardRect, cornerWidth: 7, cornerHeight: 7, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 12, color: NSColor.black.withAlphaComponent(0.55).cgColor)
        ctx.setFillColor(NSColor(srgbRed: 0.11, green: 0.12, blue: 0.15, alpha: 0.96).cgColor)
        ctx.addPath(roundedPath)
        ctx.fillPath()
        ctx.restoreGState()

        ctx.addPath(roundedPath)
        ctx.clip()

        let (centerPX, centerPY) = snapshot.pixelCoordinates(for: cursorGlobalPoint)
        let scale = max(1.0, snapshot.scaleFactor)

        // Selection pixel bounds if we should tint mask / border inside the magnifier
        let selPixelRect: CGRect? = selectionGlobalRect.flatMap { sel in
            CoordinateConverter.pixelCropRect(
                for: sel,
                in: snapshot.screenFrame,
                imagePixelWidth: snapshot.cgImage.width,
                imagePixelHeight: snapshot.cgImage.height
            )
        }

        let themeColor = prefs.themeColor
        let anchorBorderColor = prefs.anchorBorderColor
        let maskAlpha = CGFloat(cfg.maskOpacity)
        let maskBase = NSColor.fromHex(cfg.maskColorHex) ?? .black
        let anchorPixelCenters: [CGPoint] = {
            guard cfg.magnifierShowAnchors, cfg.showAnchors, let s = selPixelRect else { return [] }
            return [
                CGPoint(x: s.minX, y: s.minY),
                CGPoint(x: s.midX, y: s.minY),
                CGPoint(x: s.maxX, y: s.minY),
                CGPoint(x: s.minX, y: s.midY),
                CGPoint(x: s.maxX, y: s.midY),
                CGPoint(x: s.minX, y: s.maxY),
                CGPoint(x: s.midX, y: s.maxY),
                CGPoint(x: s.maxX, y: s.maxY)
            ]
        }()
        let anchorOuterR = 5.0 * scale
        let anchorInnerR = max(1.0, anchorOuterR - 1.8 * scale)

        // Draw 15x15 physical pixel cells (row 0 = top, row 14 = bottom)
        for row in 0..<gridCount {
            let py = centerPY + (row - halfGrid)
            let cellY = gridRect.maxY - CGFloat(row + 1) * cellSize
            for col in 0..<gridCount {
                let px = centerPX + (col - halfGrid)
                let cellX = gridRect.minX + CGFloat(col) * cellSize
                let cellRect = CGRect(x: cellX, y: cellY, width: cellSize, height: cellSize)

                let rgb = snapshot.pixelBuffer.pixelAt(x: px, y: py)
                ctx.setFillColor(rgb.nsColor.cgColor)
                ctx.fill(cellRect)

                if let sRect = selPixelRect {
                    let pt = CGPoint(x: CGFloat(px) + 0.5, y: CGFloat(py) + 0.5)
                    let inside = sRect.contains(pt)
                    if cfg.magnifierShowMask && !inside {
                        ctx.setFillColor(maskBase.withAlphaComponent(maskAlpha * 0.75).cgColor)
                        ctx.fill(cellRect)
                    }
                    if cfg.magnifierShowBorder && inside {
                        let bw = max(1.0, CGFloat(cfg.borderWidth) * scale)
                        let inner = sRect.insetBy(dx: bw, dy: bw)
                        if inner.isNull || !inner.contains(pt) {
                            ctx.setFillColor(themeColor.withAlphaComponent(0.65).cgColor)
                            ctx.fill(cellRect)
                        }
                    }
                    if !anchorPixelCenters.isEmpty {
                        for center in anchorPixelCenters {
                            let dist = hypot(pt.x - center.x, pt.y - center.y)
                            if dist <= anchorInnerR {
                                ctx.setFillColor(themeColor.withAlphaComponent(0.92).cgColor)
                                ctx.fill(cellRect)
                                break
                            } else if dist <= anchorOuterR {
                                ctx.setFillColor(anchorBorderColor.withAlphaComponent(0.92).cgColor)
                                ctx.fill(cellRect)
                                break
                            }
                        }
                    }
                }
            }
        }

        // Subtle pixel grid lines
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.11).cgColor)
        ctx.setLineWidth(0.5)
        for i in 1..<gridCount {
            let x = gridRect.minX + CGFloat(i) * cellSize
            ctx.move(to: CGPoint(x: x, y: gridRect.minY))
            ctx.addLine(to: CGPoint(x: x, y: gridRect.maxY))

            let y = gridRect.minY + CGFloat(i) * cellSize
            ctx.move(to: CGPoint(x: gridRect.minX, y: y))
            ctx.addLine(to: CGPoint(x: gridRect.maxX, y: y))
        }
        ctx.strokePath()

        // Crosshair bands & highlighted center pixel
        let centerCellRect = CGRect(
            x: gridRect.minX + CGFloat(halfGrid) * cellSize,
            y: gridRect.maxY - CGFloat(halfGrid + 1) * cellSize,
            width: cellSize,
            height: cellSize
        )
        ctx.setFillColor(themeColor.withAlphaComponent(0.20).cgColor)
        ctx.fill(CGRect(x: centerCellRect.minX, y: gridRect.minY, width: cellSize, height: gridSide))
        ctx.fill(CGRect(x: gridRect.minX, y: centerCellRect.minY, width: gridSide, height: cellSize))

        ctx.setStrokeColor(NSColor.systemYellow.cgColor)
        ctx.setLineWidth(1.6)
        ctx.stroke(centerCellRect.insetBy(dx: 0.5, dy: 0.5))

        // Info footer separator
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
        ctx.setLineWidth(1.0)
        ctx.move(to: CGPoint(x: cardRect.minX, y: gridRect.minY))
        ctx.addLine(to: CGPoint(x: cardRect.maxX, y: gridRect.minY))
        ctx.strokePath()

        // Text info inside footer (pure CoreText — zero UIFoundation / NSGraphicsContext swapping!)
        let centerRGB = snapshot.pixelBuffer.pixelAt(x: centerPX, y: centerPY)
        let colorStr = prefs.formatPixelColor(centerRGB)
        let coordText: String
        if let sel = selectionGlobalRect, sel.width >= 2 || !cfg.hide1x1Hint {
            coordText = "\(Int(round(sel.width))) × \(Int(round(sel.height)))"
        } else {
            coordText = "(\(centerPX), \(centerPY))"
        }

        CoreTextRenderer.drawLine(
            coordText,
            atBottomLeft: CGPoint(x: cardRect.minX + 8, y: gridRect.minY - 17),
            font: Self.monoFont,
            color: Self.primaryTextCGColor,
            in: ctx
        )

        // Swatch chip + color value
        let swatchRect = CGRect(x: cardRect.minX + 8, y: gridRect.minY - 35, width: 12, height: 12)
        ctx.setFillColor(centerRGB.nsColor.cgColor)
        ctx.fill(swatchRect)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.8).cgColor)
        ctx.setLineWidth(1.0)
        ctx.stroke(swatchRect)

        CoreTextRenderer.drawLine(
            colorStr,
            atBottomLeft: CGPoint(x: swatchRect.maxX + 6, y: gridRect.minY - 36),
            font: Self.monoFont,
            color: Self.primaryTextCGColor,
            in: ctx
        )

        if showHints {
            CoreTextRenderer.drawLine(
                tr("Shift 切换 · C 复制色值", "Shift: RGB/HEX · C: Copy"),
                atBottomLeft: CGPoint(x: cardRect.minX + 8, y: cardRect.minY + 6),
                font: Self.hintFont,
                color: Self.hintTextCGColor,
                in: ctx
            )
        }

        // Outer border
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.24).cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(roundedPath)
        ctx.strokePath()
    }
}
