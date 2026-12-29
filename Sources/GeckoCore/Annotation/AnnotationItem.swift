import AppKit
import CoreGraphics
import Foundation

public enum AnnotationToolType: String, CaseIterable, Codable {
    case rectangle
    case ellipse
    case line
    case arrow
    case pencil
    case marker
    case mosaic
    case text
    case counter
    case eraser

    public var displayName: String {
        switch self {
        case .rectangle: return "矩形框"
        case .ellipse: return "椭圆框"
        case .line: return "直线"
        case .arrow: return "箭头"
        case .pencil: return "画笔"
        case .marker: return "记号笔"
        case .mosaic: return "马赛克/模糊"
        case .text: return "文字"
        case .counter: return "序号标号"
        case .eraser: return "橡皮擦"
        }
    }

    public var sfSymbolName: String {
        switch self {
        case .rectangle: return "rectangle"
        case .ellipse: return "oval"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .pencil: return "pencil.tip"
        case .marker: return "highlighter"
        case .mosaic: return "checkerboard.rectangle"
        case .text: return "textformat"
        case .counter: return "1.circle"
        case .eraser: return "eraser"
        }
    }
}

public enum MosaicEffectMode: String, CaseIterable, Codable {
    case pixelate = "pixelate"
    case gaussianBlur = "blur"

    public var displayName: String {
        switch self {
        case .pixelate: return "马赛克"
        case .gaussianBlur: return "模糊"
        }
    }
}

public enum MosaicAreaMode: String, CaseIterable, Codable {
    case rectangle = "rect"
    case brush = "brush"

    public var displayName: String {
        switch self {
        case .rectangle: return "矩形"
        case .brush: return "涂抹"
        }
    }
}

public struct AnnotationStyle: Codable, Equatable {
    public var colorHex: String
    public var lineWidth: CGFloat
    public var fontSize: CGFloat
    public var isFilled: Bool
    public var mosaicEffect: MosaicEffectMode
    public var mosaicAreaMode: MosaicAreaMode
    public var mosaicIntensity: CGFloat

    public init(
        colorHex: String = "#EF4444",
        lineWidth: CGFloat = 3.0,
        fontSize: CGFloat = 18.0,
        isFilled: Bool = false,
        mosaicEffect: MosaicEffectMode = .pixelate,
        mosaicAreaMode: MosaicAreaMode = .brush,
        mosaicIntensity: CGFloat = 14.0
    ) {
        self.colorHex = colorHex
        self.lineWidth = lineWidth
        self.fontSize = fontSize
        self.isFilled = isFilled
        self.mosaicEffect = mosaicEffect
        self.mosaicAreaMode = mosaicAreaMode
        self.mosaicIntensity = mosaicIntensity
    }

    public var nsColor: NSColor {
        NSColor.fromHex(colorHex) ?? .systemRed
    }

    public static let presetPaletteHexes: [String] = [
        "#EF4444", "#F97316", "#EAB308", "#22C55E",
        "#06B6D4", "#18A0FB", "#A855F7", "#FFFFFF", "#111827"
    ]
}

/// All coordinates inside `AnnotationItem` are in selection-local AppKit logical points
/// (origin `(0, 0)` at bottom-left of the selection rectangle).
public struct AnnotationItem: Identifiable, Codable, Equatable {
    public var id: UUID
    public var tool: AnnotationToolType
    public var style: AnnotationStyle
    public var startPoint: CGPoint
    public var endPoint: CGPoint
    public var points: [CGPoint]
    public var text: String
    public var counterNumber: Int

    public init(
        id: UUID = UUID(),
        tool: AnnotationToolType,
        style: AnnotationStyle,
        startPoint: CGPoint = .zero,
        endPoint: CGPoint = .zero,
        points: [CGPoint] = [],
        text: String = "",
        counterNumber: Int = 1
    ) {
        self.id = id
        self.tool = tool
        self.style = style
        self.startPoint = startPoint
        self.endPoint = endPoint
        self.points = points
        self.text = text
        self.counterNumber = counterNumber
    }

    public var geometricRect: CGRect {
        CGRect(
            x: min(startPoint.x, endPoint.x),
            y: min(startPoint.y, endPoint.y),
            width: abs(endPoint.x - startPoint.x),
            height: abs(endPoint.y - startPoint.y)
        )
    }

    public func boundingBox() -> CGRect {
        let pad = max(style.lineWidth, 8.0)
        switch tool {
        case .rectangle, .ellipse:
            return geometricRect.insetBy(dx: -pad, dy: -pad)
        case .line, .arrow:
            return geometricRect.insetBy(dx: -pad - 6, dy: -pad - 6)
        case .pencil, .marker:
            guard let first = points.first else { return .zero }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in points {
                minX = min(minX, p.x)
                maxX = max(maxX, p.x)
                minY = min(minY, p.y)
                maxY = max(maxY, p.y)
            }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                .insetBy(dx: -pad - 4, dy: -pad - 4)
        case .mosaic:
            if style.mosaicAreaMode == .rectangle {
                return geometricRect
            } else {
                guard let first = points.first else { return .zero }
                var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
                for p in points {
                    minX = min(minX, p.x)
                    maxX = max(maxX, p.x)
                    minY = min(minY, p.y)
                    maxY = max(maxY, p.y)
                }
                let r = max(12, style.lineWidth * 3.0)
                return CGRect(x: minX - r, y: minY - r, width: (maxX - minX) + r * 2, height: (maxY - minY) + r * 2)
            }
        case .text:
            let size = AnnotationRenderer.measureText(text.isEmpty ? " " : text, fontSize: style.fontSize)
            // startPoint is top-left anchor of the text block in visual terms -> bottom-left rect:
            return CGRect(
                x: startPoint.x - 4,
                y: startPoint.y - size.height - 4,
                width: size.width + 8,
                height: size.height + 8
            )
        case .counter:
            let radius = max(12.0, 9.0 + style.lineWidth * 1.5)
            return CGRect(
                x: startPoint.x - radius,
                y: startPoint.y - radius,
                width: radius * 2,
                height: radius * 2
            )
        case .eraser:
            guard let first = points.first else { return .zero }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in points {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            let r = AnnotationRenderer.eraserStrokeWidth(for: style) * 0.5
            return CGRect(x: minX - r, y: minY - r, width: (maxX - minX) + r * 2, height: (maxY - minY) + r * 2)
        }
    }

    public func hitTest(at point: CGPoint, tolerance: CGFloat = 7.0) -> Bool {
        switch tool {
        case .eraser:
            return false
        case .mosaic:
            return boundingBox().insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        case .rectangle:
            let r = geometricRect
            if style.isFilled {
                return r.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
            }
            let outer = r.insetBy(dx: -(style.lineWidth * 0.5 + tolerance), dy: -(style.lineWidth * 0.5 + tolerance))
            let inner = r.insetBy(dx: style.lineWidth * 0.5 + tolerance, dy: style.lineWidth * 0.5 + tolerance)
            return outer.contains(point) && (inner.isNull || inner.width <= 0 || inner.height <= 0 || !inner.contains(point))
        case .ellipse:
            let r = geometricRect
            guard r.width > 1, r.height > 1 else { return r.insetBy(dx: -tolerance, dy: -tolerance).contains(point) }
            let cx = r.midX, cy = r.midY
            let rx = r.width * 0.5, ry = r.height * 0.5
            let normDist = hypot((point.x - cx) / max(1, rx), (point.y - cy) / max(1, ry))
            if style.isFilled {
                return normDist <= 1.1
            }
            let tolNorm = (tolerance + style.lineWidth) / max(8, min(rx, ry))
            return abs(normDist - 1.0) <= max(0.18, tolNorm)
        case .line, .arrow:
            return Self.distanceToSegment(point, a: startPoint, b: endPoint) <= tolerance + style.lineWidth
        case .pencil, .marker:
            guard points.count >= 2 else {
                if let first = points.first {
                    return hypot(point.x - first.x, point.y - first.y) <= tolerance + style.lineWidth
                }
                return false
            }
            let strokeHalf = (tool == .marker ? style.lineWidth * 2.2 : style.lineWidth * 0.6) + tolerance
            for i in 0..<(points.count - 1) {
                if Self.distanceToSegment(point, a: points[i], b: points[i + 1]) <= strokeHalf {
                    return true
                }
            }
            return false
        case .text, .counter:
            return boundingBox().insetBy(dx: -tolerance * 0.5, dy: -tolerance * 0.5).contains(point)
        }
    }

    public func translated(by delta: CGSize) -> AnnotationItem {
        var copy = self
        copy.startPoint = CGPoint(x: startPoint.x + delta.width, y: startPoint.y + delta.height)
        copy.endPoint = CGPoint(x: endPoint.x + delta.width, y: endPoint.y + delta.height)
        copy.points = points.map { CGPoint(x: $0.x + delta.width, y: $0.y + delta.height) }
        return copy
    }

    private static func distanceToSegment(_ p: CGPoint, a: CGPoint, b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        guard lenSq > 0.0001 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0.0, min(1.0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        let proj = CGPoint(x: a.x + t * dx, y: a.y + t * dy)
        return hypot(p.x - proj.x, p.y - proj.y)
    }
}

public enum AnnotationRenderer {
    public static func eraserStrokeWidth(for style: AnnotationStyle) -> CGFloat {
        max(10.0, style.lineWidth * 4.0)
    }

    public static func drawVectorItem(_ item: AnnotationItem, in ctx: CGContext, isSelected: Bool = false) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        let color = item.style.nsColor.cgColor
        let lw = max(1.0, item.style.lineWidth)

        switch item.tool {
        case .mosaic:
            break // Handled by CoreImage filter pass before vector items!

        case .rectangle:
            let rect = item.geometricRect
            if item.style.isFilled {
                ctx.setFillColor(item.style.nsColor.withAlphaComponent(0.35).cgColor)
                ctx.fill(rect)
                ctx.setStrokeColor(color)
                ctx.setLineWidth(lw)
                ctx.stroke(rect)
            } else {
                ctx.setStrokeColor(color)
                ctx.setLineWidth(lw)
                ctx.stroke(rect)
            }

        case .ellipse:
            let rect = item.geometricRect
            if item.style.isFilled {
                ctx.setFillColor(item.style.nsColor.withAlphaComponent(0.35).cgColor)
                ctx.fillEllipse(in: rect)
                ctx.setStrokeColor(color)
                ctx.setLineWidth(lw)
                ctx.strokeEllipse(in: rect)
            } else {
                ctx.setStrokeColor(color)
                ctx.setLineWidth(lw)
                ctx.strokeEllipse(in: rect)
            }

        case .line:
            ctx.setStrokeColor(color)
            ctx.setLineWidth(lw)
            ctx.setLineCap(.round)
            ctx.move(to: item.startPoint)
            ctx.addLine(to: item.endPoint)
            ctx.strokePath()

        case .arrow:
            drawTaperedArrow(from: item.startPoint, to: item.endPoint, lineWidth: lw, color: color, in: ctx)

        case .pencil:
            drawSmoothStroke(points: item.points, width: lw, color: color, alpha: 1.0, blendMode: .normal, in: ctx)

        case .marker:
            drawSmoothStroke(
                points: item.points,
                width: max(10.0, lw * 4.2),
                color: item.style.nsColor.withAlphaComponent(0.38).cgColor,
                alpha: 1.0,
                blendMode: .normal,
                lineCap: .square,
                in: ctx
            )

        case .text:
            guard !item.text.isEmpty else { break }
            drawTextItem(item, in: ctx)

        case .counter:
            drawCounterBadge(item, in: ctx)

        case .eraser:
            // Must be called inside a CGContext transparency layer so `.clear` only erases annotations, revealing base image!
            drawSmoothStroke(
                points: item.points,
                width: eraserStrokeWidth(for: item.style),
                color: NSColor.black.cgColor,
                alpha: 1.0,
                blendMode: .clear,
                lineCap: .round,
                in: ctx
            )
        }

        if isSelected {
            let box = item.boundingBox()
            ctx.setStrokeColor(NSColor.systemCyan.cgColor)
            ctx.setLineWidth(1.2)
            ctx.setLineDash(phase: 0, lengths: [4, 3])
            ctx.stroke(box)
        }
    }

    /// Draws Snipaste's signature sleek tapered arrow!
    private static func drawTaperedArrow(
        from start: CGPoint,
        to end: CGPoint,
        lineWidth: CGFloat,
        color: CGColor,
        in ctx: CGContext
    ) {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 2.0 else { return }

        let angle = atan2(dy, dx)
        let headLength = min(length * 0.55, max(13.0, lineWidth * 4.4))
        let headWidth = max(10.0, lineWidth * 3.6)
        let neckWidth = max(2.2, lineWidth * 1.05)
        let tailWidth = max(1.0, lineWidth * 0.28)

        let ux = cos(angle)
        let uy = sin(angle)
        let px = -uy
        let py = ux

        let neckCenter = CGPoint(x: end.x - ux * (headLength * 0.72), y: end.y - uy * (headLength * 0.72))
        let barbBase = CGPoint(x: end.x - ux * headLength, y: end.y - uy * headLength)

        let tailLeft = CGPoint(x: start.x + px * tailWidth * 0.5, y: start.y + py * tailWidth * 0.5)
        let tailRight = CGPoint(x: start.x - px * tailWidth * 0.5, y: start.y - py * tailWidth * 0.5)
        let neckLeft = CGPoint(x: neckCenter.x + px * neckWidth * 0.5, y: neckCenter.y + py * neckWidth * 0.5)
        let neckRight = CGPoint(x: neckCenter.x - px * neckWidth * 0.5, y: neckCenter.y - py * neckWidth * 0.5)
        let wingLeft = CGPoint(x: barbBase.x + px * headWidth * 0.5, y: barbBase.y + py * headWidth * 0.5)
        let wingRight = CGPoint(x: barbBase.x - px * headWidth * 0.5, y: barbBase.y - py * headWidth * 0.5)

        let path = CGMutablePath()
        path.move(to: tailLeft)
        path.addLine(to: neckLeft)
        path.addLine(to: wingLeft)
        path.addLine(to: end)
        path.addLine(to: wingRight)
        path.addLine(to: neckRight)
        path.addLine(to: tailRight)
        path.closeSubpath()

        ctx.setFillColor(color)
        ctx.addPath(path)
        ctx.fillPath()
    }

    private static func drawSmoothStroke(
        points: [CGPoint],
        width: CGFloat,
        color: CGColor,
        alpha: CGFloat,
        blendMode: CGBlendMode,
        lineCap: CGLineCap = .round,
        in ctx: CGContext
    ) {
        guard !points.isEmpty else { return }
        ctx.setAlpha(alpha)
        ctx.setBlendMode(blendMode)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.setLineCap(lineCap)
        ctx.setLineJoin(.round)

        if points.count == 1 {
            let p = points[0]
            ctx.setFillColor(color)
            ctx.fillEllipse(in: CGRect(x: p.x - width * 0.5, y: p.y - width * 0.5, width: width, height: width))
            return
        }

        let path = CGMutablePath()
        path.move(to: points[0])
        if points.count == 2 {
            path.addLine(to: points[1])
        } else {
            for i in 1..<(points.count - 1) {
                let mid = CGPoint(
                    x: (points[i].x + points[i + 1].x) * 0.5,
                    y: (points[i].y + points[i + 1].y) * 0.5
                )
                path.addQuadCurve(to: mid, control: points[i])
            }
            if let last = points.last {
                path.addLine(to: last)
            }
        }
        ctx.addPath(path)
        ctx.strokePath()
    }

    public static func measureText(_ text: String, fontSize: CGFloat) -> CGSize {
        let font = NSFont.systemFont(ofSize: max(10, fontSize), weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let size = (text as NSString).boundingRect(
            with: NSSize(width: 1200, height: 1200),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        ).size
        return CGSize(width: ceil(max(16, size.width)), height: ceil(max(fontSize * 1.25, size.height)))
    }

    private static func drawTextItem(_ item: AnnotationItem, in ctx: CGContext) {
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        defer { NSGraphicsContext.restoreGraphicsState() }

        let font = NSFont.systemFont(ofSize: max(10, item.style.fontSize), weight: .medium)
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.45)
        shadow.shadowBlurRadius = 2.0
        shadow.shadowOffset = NSSize(width: 0, height: -1)

        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: item.style.nsColor,
            .shadow: shadow
        ]
        let size = measureText(item.text, fontSize: item.style.fontSize)
        let drawRect = NSRect(
            x: item.startPoint.x,
            y: item.startPoint.y - size.height,
            width: size.width + 6,
            height: size.height
        )
        (item.text as NSString).draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs)
    }

    private static func drawCounterBadge(_ item: AnnotationItem, in ctx: CGContext) {
        let radius = max(12.0, 9.0 + item.style.lineWidth * 1.5)
        let circleRect = CGRect(
            x: item.startPoint.x - radius,
            y: item.startPoint.y - radius,
            width: radius * 2,
            height: radius * 2
        )

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1.5), blur: 3.0, color: NSColor.black.withAlphaComponent(0.4).cgColor)
        ctx.setFillColor(item.style.nsColor.cgColor)
        ctx.fillEllipse(in: circleRect)
        ctx.restoreGState()

        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.8)
        ctx.strokeEllipse(in: circleRect)

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        defer { NSGraphicsContext.restoreGraphicsState() }

        let label = "\(item.counterNumber)" as NSString
        let font = NSFont.systemFont(ofSize: radius * 1.1, weight: .bold)
        let lum = item.style.nsColor.usingColorSpace(.sRGB).map {
            0.299 * $0.redComponent + 0.587 * $0.greenComponent + 0.114 * $0.blueComponent
        } ?? 0.3
        let textColor: NSColor = lum > 0.72 ? .black : .white
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor
        ]
        let textSize = label.size(withAttributes: attrs)
        let textPoint = NSPoint(
            x: item.startPoint.x - textSize.width * 0.5,
            y: item.startPoint.y - textSize.height * 0.5
        )
        label.draw(at: textPoint, withAttributes: attrs)
    }

    public static func addMosaicClipPath(for item: AnnotationItem, in ctx: CGContext) {
        if item.style.mosaicAreaMode == .rectangle {
            ctx.addRect(item.geometricRect)
        } else {
            let strokeWidth = max(14.0, item.style.lineWidth * 5.0)
            if item.points.count == 1, let p = item.points.first {
                ctx.addEllipse(in: CGRect(x: p.x - strokeWidth * 0.5, y: p.y - strokeWidth * 0.5, width: strokeWidth, height: strokeWidth))
            } else if item.points.count >= 2 {
                let raw = CGMutablePath()
                raw.move(to: item.points[0])
                for p in item.points.dropFirst() {
                    raw.addLine(to: p)
                }
                let stroked = raw.copy(strokingWithWidth: strokeWidth, lineCap: .round, lineJoin: .round, miterLimit: 4)
                ctx.addPath(stroked)
            }
        }
    }
}
