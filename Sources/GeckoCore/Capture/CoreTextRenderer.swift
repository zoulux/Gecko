import AppKit
import CoreFoundation
import CoreGraphics
import CoreText
import Foundation

/// Crash-proof, zero-`UIFoundation` CoreText renderer for `CGContext` views and offscreen compositors.
///
/// Why this exists:
/// Calling `(str as NSString).draw(at:withAttributes:)` or `.size(withAttributes:)` inside `NSView.draw(_:)`
/// routes Swift bridged dictionaries through `UIFoundation`'s shared `__NSStringDrawingEngine` /
/// `NSAttributeDictionary` cache and swaps `NSGraphicsContext.current`. On macOS 26/27 (`UIFoundation 1057+`),
/// high-frequency 120Hz redraws (such as the screenshot magnifier loupe and window size badge) intermittently
/// trigger `NSInvalidArgumentException` (`attempt to insert nil object from objects[0]`) inside
/// `CoreText::TAttributes::ApplyFont`.
///
/// `CoreTextRenderer` eliminates that entire failure class by:
/// 1. Caching `CTFont` instances in a thread-safe lock-protected pool (with guaranteed fallback for invalid custom font names).
/// 2. Constructing attributes exclusively via C `CFDictionaryCreate` (`kCFTypeDictionaryKeyCallBacks` /
///    `kCFTypeDictionaryValueCallBacks`) with verified non-null `CTFont` and `CGColor` pointers.
/// 3. Measuring and drawing directly into `CGContext` with `CTLine` / `CTFramesetter` — never touching
///    `__NSStringDrawingEngine`, `NSAttributeDictionary`, `_SwiftDeferredNSDictionary`, or `NSGraphicsContext.current`.
public enum CoreTextRenderer {
    public struct LineMetrics: Sendable, Equatable {
        public let width: CGFloat
        public let height: CGFloat
        public let ascent: CGFloat
        public let descent: CGFloat
        public let leading: CGFloat

        public var size: CGSize {
            CGSize(width: width, height: height)
        }
    }

    private struct FontCacheKey: Hashable {
        let family: String
        let sizeMilli: Int
        let weightMilli: Int
        let monospacedSystem: Bool
        let monospacedDigits: Bool
    }

    private static let fontLock = NSLock()
    private nonisolated(unsafe) static var fontCache: [FontCacheKey: CTFont] = [:]

    // MARK: - Thread-Safe Cached CTFont Resolution

    public static func monospacedSystemFont(size: CGFloat, weight: NSFont.Weight = .medium) -> CTFont {
        let clamped = max(6.0, min(200.0, size))
        let key = FontCacheKey(
            family: "__mono_sys__",
            sizeMilli: Int(round(clamped * 1000)),
            weightMilli: Int(round(weight.rawValue * 1000)),
            monospacedSystem: true,
            monospacedDigits: true
        )
        fontLock.lock()
        if let cached = fontCache[key] {
            fontLock.unlock()
            return cached
        }
        fontLock.unlock()

        let resolved: CTFont = (NSFont.monospacedSystemFont(ofSize: clamped, weight: weight) as CTFont?)
            ?? CTFontCreateUIFontForLanguage(.userFixedPitch, clamped, nil)
            ?? CTFontCreateWithName("Menlo" as CFString, clamped, nil)

        fontLock.lock()
        if fontCache.count > 256 {
            fontCache.removeAll(keepingCapacity: true)
        }
        fontCache[key] = resolved
        fontLock.unlock()
        return resolved
    }

    public static func systemFont(
        size: CGFloat,
        weight: NSFont.Weight = .regular,
        monospacedDigits: Bool = false
    ) -> CTFont {
        let clamped = max(6.0, min(200.0, size))
        let key = FontCacheKey(
            family: "__sys__",
            sizeMilli: Int(round(clamped * 1000)),
            weightMilli: Int(round(weight.rawValue * 1000)),
            monospacedSystem: false,
            monospacedDigits: monospacedDigits
        )
        fontLock.lock()
        if let cached = fontCache[key] {
            fontLock.unlock()
            return cached
        }
        fontLock.unlock()

        let nsFont: NSFont = monospacedDigits
            ? NSFont.monospacedDigitSystemFont(ofSize: clamped, weight: weight)
            : NSFont.systemFont(ofSize: clamped, weight: weight)
        let resolved: CTFont = (nsFont as CTFont?)
            ?? CTFontCreateUIFontForLanguage(.system, clamped, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, clamped, nil)

        fontLock.lock()
        if fontCache.count > 256 {
            fontCache.removeAll(keepingCapacity: true)
        }
        fontCache[key] = resolved
        fontLock.unlock()
        return resolved
    }

    public static func namedOrSystemFont(
        name: String,
        size: CGFloat,
        weight: NSFont.Weight = .regular,
        monospacedDigits: Bool = false
    ) -> CTFont {
        let clamped = max(6.0, min(200.0, size))
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "SF Pro" || trimmed == ".AppleSystemUIFont" {
            return systemFont(size: clamped, weight: weight, monospacedDigits: monospacedDigits)
        }

        let key = FontCacheKey(
            family: trimmed,
            sizeMilli: Int(round(clamped * 1000)),
            weightMilli: Int(round(weight.rawValue * 1000)),
            monospacedSystem: false,
            monospacedDigits: monospacedDigits
        )
        fontLock.lock()
        if let cached = fontCache[key] {
            fontLock.unlock()
            return cached
        }
        fontLock.unlock()

        let resolved: CTFont
        if let customNS = NSFont(name: trimmed, size: clamped) {
            resolved = customNS as CTFont
        } else {
            resolved = systemFont(size: clamped, weight: weight, monospacedDigits: monospacedDigits)
        }

        fontLock.lock()
        if fontCache.count > 256 {
            fontCache.removeAll(keepingCapacity: true)
        }
        fontCache[key] = resolved
        fontLock.unlock()
        return resolved
    }

    public static func uiFont(
        prefs: AppPreferences,
        scale: CGFloat = 1.0,
        weight: NSFont.Weight = .regular,
        monospacedDigits: Bool = false
    ) -> CTFont {
        let sz = max(9.5, min(22.0, CGFloat(prefs.config.uiFontSize) * scale))
        return namedOrSystemFont(
            name: prefs.config.uiFontName,
            size: sz,
            weight: weight,
            monospacedDigits: monospacedDigits
        )
    }

    // MARK: - Pure CoreFoundation CFAttributedString Builder

    private static func makeCFAttributedString(
        _ text: String,
        font: CTFont,
        color: CGColor,
        paragraphStyle: CTParagraphStyle? = nil
    ) -> CFAttributedString? {
        guard !text.isEmpty else { return nil }

        var keys: [UnsafeRawPointer?] = [
            UnsafeRawPointer(Unmanaged.passUnretained(kCTFontAttributeName).toOpaque()),
            UnsafeRawPointer(Unmanaged.passUnretained(kCTForegroundColorAttributeName).toOpaque())
        ]
        var values: [UnsafeRawPointer?] = [
            UnsafeRawPointer(Unmanaged.passUnretained(font).toOpaque()),
            UnsafeRawPointer(Unmanaged.passUnretained(color).toOpaque())
        ]
        if let ps = paragraphStyle {
            keys.append(UnsafeRawPointer(Unmanaged.passUnretained(kCTParagraphStyleAttributeName).toOpaque()))
            values.append(UnsafeRawPointer(Unmanaged.passUnretained(ps).toOpaque()))
        }

        guard keys.count == values.count,
              keys.allSatisfy({ $0 != nil }),
              values.allSatisfy({ $0 != nil }) else {
            return nil
        }

        var keyCallbacks = kCFTypeDictionaryKeyCallBacks
        var valueCallbacks = kCFTypeDictionaryValueCallBacks
        guard let cfDict = keys.withUnsafeMutableBufferPointer({ kBuf in
            values.withUnsafeMutableBufferPointer { vBuf in
                CFDictionaryCreate(
                    kCFAllocatorDefault,
                    kBuf.baseAddress,
                    vBuf.baseAddress,
                    kBuf.count,
                    &keyCallbacks,
                    &valueCallbacks
                )
            }
        }) else {
            return nil
        }

        return CFAttributedStringCreate(kCFAllocatorDefault, text as CFString, cfDict)
    }

    private static func makeParagraphStyle(
        lineBreakMode: CTLineBreakMode = .byWordWrapping,
        lineSpacing: CGFloat = 0
    ) -> CTParagraphStyle {
        var mode = lineBreakMode
        var spacing = lineSpacing
        return withUnsafePointer(to: &mode) { modePtr in
            withUnsafePointer(to: &spacing) { spacingPtr in
                let settings: [CTParagraphStyleSetting] = [
                    CTParagraphStyleSetting(
                        spec: .lineBreakMode,
                        valueSize: MemoryLayout<CTLineBreakMode>.size,
                        value: modePtr
                    ),
                    CTParagraphStyleSetting(
                        spec: .lineSpacingAdjustment,
                        valueSize: MemoryLayout<CGFloat>.size,
                        value: spacingPtr
                    )
                ]
                return CTParagraphStyleCreate(settings, settings.count)
            }
        }
    }

    // MARK: - Single-Line Measurement & Drawing (Unflipped Bottom-Left CGContext)

    public static func makeLine(
        _ text: String,
        font: CTFont,
        color: CGColor
    ) -> (line: CTLine, metrics: LineMetrics)? {
        guard let attr = makeCFAttributedString(text, font: font, color: color) else {
            return nil
        }
        let line = CTLineCreateWithAttributedString(attr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let rawWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let safeAscent = max(1.0, ascent)
        let safeDescent = max(0.0, descent)
        let safeLeading = max(0.0, leading)
        let metrics = LineMetrics(
            width: ceil(max(0.0, rawWidth)),
            height: ceil(safeAscent + safeDescent + safeLeading),
            ascent: safeAscent,
            descent: safeDescent,
            leading: safeLeading
        )
        return (line, metrics)
    }

    public static func measureLine(_ text: String, font: CTFont) -> LineMetrics {
        if let (_, metrics) = makeLine(text, font: font, color: CGColor(gray: 1.0, alpha: 1.0)) {
            return metrics
        }
        let asc = CTFontGetAscent(font)
        let desc = CTFontGetDescent(font)
        let lead = max(0.0, CTFontGetLeading(font))
        return LineMetrics(width: 0, height: ceil(asc + desc + lead), ascent: asc, descent: desc, leading: lead)
    }

    /// Draws a single line of text with `bottomLeft` representing the bottom-left corner of the line box
    /// (matching unflipped `[NSString drawAtPoint:withAttributes:]` coordinates).
    @discardableResult
    public static func drawLine(
        _ text: String,
        atBottomLeft bottomLeft: CGPoint,
        font: CTFont,
        color: CGColor,
        in ctx: CGContext
    ) -> LineMetrics? {
        guard let (line, metrics) = makeLine(text, font: font, color: color) else {
            return nil
        }
        drawPreparedLine(line, metrics: metrics, atBottomLeft: bottomLeft, in: ctx)
        return metrics
    }

    public static func drawPreparedLine(
        _ line: CTLine,
        metrics: LineMetrics,
        atBottomLeft bottomLeft: CGPoint,
        in ctx: CGContext
    ) {
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: bottomLeft.x, y: bottomLeft.y + metrics.descent)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// Optically centers a single-line glyph string (such as a counter number `"1"`, `"12"`) around `center`.
    public static func drawCenteredLine(
        _ text: String,
        centeredAt center: CGPoint,
        font: CTFont,
        color: CGColor,
        in ctx: CGContext
    ) {
        guard let (line, metrics) = makeLine(text, font: font, color: color) else { return }
        ctx.saveGState()
        ctx.textMatrix = .identity
        let x = center.x - metrics.width * 0.5
        let baselineY = center.y - (metrics.ascent - metrics.descent) * 0.5
        ctx.textPosition = CGPoint(x: x, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    // MARK: - Multi-Line Measurement & Drawing (Annotations & Text-to-Image Pins)

    public static func measureTextBlock(
        _ text: String,
        font: CTFont,
        maxWidth: CGFloat = 1200,
        maxHeight: CGFloat = 10_000,
        lineSpacing: CGFloat = 0
    ) -> CGSize {
        let minHeight = ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + max(0, CTFontGetLeading(font)))
        guard !text.isEmpty else {
            return CGSize(width: 16, height: max(12, minHeight))
        }
        let ps = makeParagraphStyle(lineBreakMode: .byWordWrapping, lineSpacing: lineSpacing)
        guard let attr = makeCFAttributedString(text, font: font, color: CGColor(gray: 1.0, alpha: 1.0), paragraphStyle: ps) else {
            return CGSize(width: 16, height: max(12, minHeight))
        }
        let framesetter = CTFramesetterCreateWithAttributedString(attr)
        var fitRange = CFRange(location: 0, length: 0)
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            CGSize(width: max(16, maxWidth), height: max(16, maxHeight)),
            &fitRange
        )
        return CGSize(
            width: ceil(max(16, suggested.width)),
            height: ceil(max(minHeight, suggested.height))
        )
    }

    public static func drawTextBlock(
        _ text: String,
        in rect: CGRect,
        font: CTFont,
        color: CGColor,
        lineSpacing: CGFloat = 0,
        shadowColor: CGColor? = nil,
        shadowOffset: CGSize = CGSize(width: 0, height: -1),
        shadowBlur: CGFloat = 2.0,
        ctx: CGContext
    ) {
        guard !text.isEmpty, rect.width >= 1, rect.height >= 1 else { return }
        let ps = makeParagraphStyle(lineBreakMode: .byWordWrapping, lineSpacing: lineSpacing)
        guard let attr = makeCFAttributedString(text, font: font, color: color, paragraphStyle: ps) else {
            return
        }
        drawAttributedTextBlock(
            attr,
            in: rect,
            shadowColor: shadowColor,
            shadowOffset: shadowOffset,
            shadowBlur: shadowBlur,
            ctx: ctx
        )
    }

    public static func drawAttributedTextBlock(
        _ attrString: CFAttributedString,
        in rect: CGRect,
        shadowColor: CGColor? = nil,
        shadowOffset: CGSize = .zero,
        shadowBlur: CGFloat = 0,
        ctx: CGContext
    ) {
        guard CFAttributedStringGetLength(attrString) > 0, rect.width >= 1, rect.height >= 1 else { return }
        let framesetter = CTFramesetterCreateWithAttributedString(attrString)
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)

        ctx.saveGState()
        ctx.textMatrix = .identity
        if let sc = shadowColor {
            ctx.setShadow(offset: shadowOffset, blur: shadowBlur, color: sc)
        }
        CTFrameDraw(frame, ctx)
        ctx.restoreGState()
    }
}
