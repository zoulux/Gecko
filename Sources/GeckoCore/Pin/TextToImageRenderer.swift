import AppKit
import CoreGraphics
import Foundation

public struct RenderedTextPin {
    public let cgImage: CGImage
    public let logicalSize: NSSize
    public let sourceText: String
}

/// Implements `贴图 -> 转换 -> 文字转图片` (including smart color-value card detection).
public enum TextToImageRenderer {

    /// Checks whether a string looks like a local filesystem path when `不把文件路径转化成贴图` is enabled.
    public static func looksLikeFilePath(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains("\n") else { return false }
        if trimmed.hasPrefix("file://") { return true }
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            return FileManager.default.fileExists(atPath: expanded)
        }
        return false
    }

    /// Parses `#RRGGBB` or `rgb(r, g, b)` strings into an NSColor for Snipaste color-card pinning.
    public static func parseColorString(_ text: String) -> NSColor? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hexColor = NSColor.fromHex(trimmed) {
            return hexColor
        }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("rgb(") && lower.hasSuffix(")") {
            let inner = lower.dropFirst(4).dropLast()
            let comps = inner.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if comps.count == 3, comps.allSatisfy({ (0...255).contains($0) }) {
                return NSColor(
                    srgbRed: CGFloat(comps[0]) / 255.0,
                    green: CGFloat(comps[1]) / 255.0,
                    blue: CGFloat(comps[2]) / 255.0,
                    alpha: 1.0
                )
            }
        }
        return nil
    }

    public static func render(
        text: String,
        attributedHTML: NSAttributedString? = nil,
        prefs: AppPreferences = .shared,
        scaleFactor: CGFloat = NSScreen.main?.backingScaleFactor ?? 2.0
    ) -> RenderedTextPin? {
        let cfg = prefs.config
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if cfg.doNotConvertFilePathsToPin && looksLikeFilePath(trimmed) {
            return nil
        }

        // Special Snipaste feature: if clipboard text is a color code, render a crisp color swatch card!
        if let detectedColor = parseColorString(trimmed) {
            return renderColorCard(color: detectedColor, label: trimmed, scale: max(2.0, scaleFactor))
        }

        let padding = CGFloat(max(2, cfg.textPinPadding))
        let maxContentWidth = CGFloat(max(80, cfg.textPinMaxWidth)) - padding * 2
        let bgColor = NSColor.fromHex(cfg.textPinBackgroundHex) ?? .white
        let fgColor = NSColor.fromHex(cfg.textPinTextColorHex) ?? .black
        let fontSize = CGFloat(max(9, cfg.textPinFontSize))
        let ctFont = CoreTextRenderer.namedOrSystemFont(name: cfg.textPinFontName, size: fontSize)

        let useRichHTML = (!cfg.ignoreHTMLWhenConvertingText && attributedHTML != nil && (attributedHTML?.length ?? 0) > 0)
        let measuredSize: CGSize
        if useRichHTML, let htmlAttr = attributedHTML {
            let framesetter = CTFramesetterCreateWithAttributedString(htmlAttr as CFAttributedString)
            var fitRange = CFRange(location: 0, length: 0)
            measuredSize = CTFramesetterSuggestFrameSizeWithConstraints(
                framesetter,
                CFRange(location: 0, length: 0),
                nil,
                CGSize(width: maxContentWidth, height: 10_000),
                &fitRange
            )
        } else {
            measuredSize = CoreTextRenderer.measureTextBlock(
                text,
                font: ctFont,
                maxWidth: maxContentWidth,
                maxHeight: 10_000,
                lineSpacing: 3.0
            )
        }

        let logicalW = min(CGFloat(cfg.textPinMaxWidth), ceil(max(48, measuredSize.width)) + padding * 2)
        let logicalH = min(CGFloat(cfg.pinMaxWindowSize), ceil(max(24, measuredSize.height)) + padding * 2)
        let scale = max(2.0, scaleFactor)
        let pixelW = max(1, Int(round(logicalW * scale)))
        let pixelH = max(1, Int(round(logicalH * scale)))

        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: pixelW,
                  height: pixelH,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        ctx.scaleBy(x: scale, y: scale)
        ctx.setFillColor(bgColor.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: logicalW, height: logicalH))

        let textRect = CGRect(x: padding, y: padding, width: logicalW - padding * 2, height: logicalH - padding * 2)
        if useRichHTML, let htmlAttr = attributedHTML {
            CoreTextRenderer.drawAttributedTextBlock(htmlAttr as CFAttributedString, in: textRect, ctx: ctx)
        } else {
            CoreTextRenderer.drawTextBlock(
                text,
                in: textRect,
                font: ctFont,
                color: fgColor.cgColor,
                lineSpacing: 3.0,
                ctx: ctx
            )
        }

        guard let cgImg = ctx.makeImage() else { return nil }
        return RenderedTextPin(
            cgImage: cgImg,
            logicalSize: NSSize(width: logicalW, height: logicalH),
            sourceText: text
        )
    }

    private static func renderColorCard(color: NSColor, label: String, scale: CGFloat) -> RenderedTextPin? {
        let logicalW: CGFloat = 156
        let logicalH: CGFloat = 76
        let pixelW = Int(logicalW * scale)
        let pixelH = Int(logicalH * scale)

        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: pixelW,
                  height: pixelH,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        ctx.scaleBy(x: scale, y: scale)
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: logicalW, height: logicalH))

        // Footer bar with text label
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.55).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: logicalW, height: 24))

        let labelFont = CoreTextRenderer.monospacedSystemFont(size: 12, weight: .semibold)
        CoreTextRenderer.drawLine(
            label,
            atBottomLeft: CGPoint(x: 10, y: 5),
            font: labelFont,
            color: NSColor.white.cgColor,
            in: ctx
        )

        guard let cgImg = ctx.makeImage() else { return nil }
        return RenderedTextPin(cgImage: cgImg, logicalSize: NSSize(width: logicalW, height: logicalH), sourceText: label)
    }
}
