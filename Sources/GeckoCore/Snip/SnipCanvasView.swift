import AppKit
import Carbon
import CoreGraphics
import CoreImage

public enum SnipResizeHandle: CaseIterable {
    case topLeft, top, topRight
    case left, right
    case bottomLeft, bottom, bottomRight
}

public enum SnipInteractionPhase: Equatable {
    case detecting
    case selecting
    case selected
}

@MainActor
public protocol SnipCanvasDelegate: AnyObject {
    var sessionPhase: SnipInteractionPhase { get }
    var selectionGlobalRect: NSRect? { get }
    var detectedRegion: DetectedRegion? { get }
    var cursorGlobalPoint: NSPoint { get }
    var activeTool: AnnotationToolType? { get }
    var currentStyle: AnnotationStyle { get }
    var annotations: [AnnotationItem] { get }
    var draftAnnotation: AnnotationItem? { get }
    var selectedAnnotationID: UUID? { get }
    var isEditingText: Bool { get }
    var isVideoModeActive: Bool { get }
    var videoRecordingState: RecordingLifecycleState { get }
    var isLongShotActive: Bool { get }

    func canvasDidMoveMouse(to globalPoint: NSPoint, on snapshot: DisplaySnapshot)
    func canvasDidMouseDown(at globalPoint: NSPoint, flags: NSEvent.ModifierFlags, clickCount: Int, on snapshot: DisplaySnapshot)
    func canvasDidMouseDrag(to globalPoint: NSPoint, flags: NSEvent.ModifierFlags, on snapshot: DisplaySnapshot)
    func canvasDidMouseUp(at globalPoint: NSPoint, flags: NSEvent.ModifierFlags, on snapshot: DisplaySnapshot)
    func canvasDidRightMouseDown(at globalPoint: NSPoint, on snapshot: DisplaySnapshot)
    func canvasDidMiddleMouseDown(at globalPoint: NSPoint, on snapshot: DisplaySnapshot)
    func canvasDidScrollWheel(deltaY: CGFloat, at globalPoint: NSPoint, on snapshot: DisplaySnapshot)
    func canvasDidKeyDown(event: NSEvent, on snapshot: DisplaySnapshot)
    func canvasDidFlagsChanged(event: NSEvent, on snapshot: DisplaySnapshot)
    func canvasDidCommitInlineText(_ text: String, at selectionLocalTopLeft: CGPoint)
}

public extension SnipCanvasDelegate {
    var isVideoModeActive: Bool { false }
    var videoRecordingState: RecordingLifecycleState { .idle }
    var isLongShotActive: Bool { false }
}

public final class SnipCanvasView: NSView, NSTextFieldDelegate {
    public let snapshot: DisplaySnapshot
    public weak var delegate: SnipCanvasDelegate?
    private let prefs: AppPreferences

    private var trackingAreaRef: NSTrackingArea?
    private var inlineTextField: NSTextField?
    private var inlineTextAnchorLocal: CGPoint = .zero

    // Cached filtered images for crisp live Mosaic/Blur preview during drawing
    private var cachedPixelatedBase: CGImage?
    private var cachedBlurredBase: CGImage?
    private var preciseScrollAccumulator: CGFloat = 0.0

    public init(snapshot: DisplaySnapshot, prefs: AppPreferences = .shared) {
        self.snapshot = snapshot
        self.prefs = prefs
        super.init(frame: NSRect(origin: .zero, size: snapshot.screenFrame.size))
        self.wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var acceptsFirstResponder: Bool { true }
    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingAreaRef {
            removeTrackingArea(old)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect, .cursorUpdate],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    public func globalPoint(from event: NSEvent) -> NSPoint {
        let local = convert(event.locationInWindow, from: nil)
        return NSPoint(
            x: snapshot.screenFrame.minX + local.x,
            y: snapshot.screenFrame.minY + local.y
        )
    }

    public func localRect(fromGlobal globalRect: NSRect) -> NSRect {
        NSRect(
            x: globalRect.minX - snapshot.screenFrame.minX,
            y: globalRect.minY - snapshot.screenFrame.minY,
            width: globalRect.width,
            height: globalRect.height
        )
    }

    // MARK: - Inline Text Editor

    public var hasActiveTextEditor: Bool {
        inlineTextField != nil
    }

    public func beginInlineTextEditing(atSelectionLocal point: CGPoint, initialText: String = "", style: AnnotationStyle, selectionGlobalRect: NSRect) {
        commitInlineTextIfNeeded()
        inlineTextAnchorLocal = point

        let selLocal = localRect(fromGlobal: selectionGlobalRect)
        let font = NSFont.systemFont(ofSize: max(10, style.fontSize), weight: .medium)
        let height = max(28, style.fontSize * 1.6)
        let fieldOrigin = NSPoint(
            x: selLocal.minX + point.x,
            y: selLocal.minY + point.y - height + 4
        )
        let maxW = max(140, selLocal.maxX - fieldOrigin.x - 6)

        let tf = NSTextField(frame: NSRect(x: fieldOrigin.x, y: fieldOrigin.y, width: min(320, maxW), height: height))
        tf.stringValue = initialText
        tf.font = font
        tf.textColor = style.nsColor
        tf.backgroundColor = NSColor.black.withAlphaComponent(0.32)
        tf.drawsBackground = true
        tf.isBordered = true
        tf.focusRingType = .exterior
        tf.placeholderString = "输入文字..."
        tf.delegate = self
        addSubview(tf)
        window?.makeFirstResponder(tf)
        inlineTextField = tf
    }

    public func commitInlineTextIfNeeded() {
        guard let tf = inlineTextField else { return }
        let text = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let anchor = inlineTextAnchorLocal
        tf.delegate = nil
        tf.removeFromSuperview()
        inlineTextField = nil
        if let win = window, win.isVisible {
            win.makeFirstResponder(self)
        }
        if !text.isEmpty {
            delegate?.canvasDidCommitInlineText(text, at: anchor)
        }
        needsDisplay = true
    }

    public func discardInlineText() {
        guard let tf = inlineTextField else { return }
        tf.delegate = nil
        tf.removeFromSuperview()
        inlineTextField = nil
        if let win = window, win.isVisible {
            win.makeFirstResponder(self)
        }
        needsDisplay = true
    }

    public func releaseCachedFilterImages() {
        cachedPixelatedBase = nil
        cachedBlurredBase = nil
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) ||
           commandSelector == #selector(NSResponder.insertNewline(_:)) {
            if NSEvent.modifierFlags.contains(.shift) && commandSelector == #selector(NSResponder.insertNewline(_:)) {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            commitInlineTextIfNeeded()
            return true
        }
        return false
    }

    // MARK: - Rendering

    public override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let cfg = prefs.config

        // Clear backing store first (window is transparent so video mode punches a crystal-clear live hole!)
        ctx.clear(bounds)

        guard let delegate = delegate else {
            ctx.saveGState()
            ctx.interpolationQuality = .none
            ctx.draw(snapshot.cgImage, in: bounds)
            ctx.restoreGState()
            return
        }

        let videoMode = delegate.isVideoModeActive
        let longShotMode = delegate.isLongShotActive
        let livePassThroughVisual = videoMode || longShotMode
        let recState = delegate.videoRecordingState
        let hideHandlesForLiveCapture = (recState == .recording || recState == .paused) || longShotMode

        // 1. Frozen full-screen snapshot background (skipped in live video / long-screenshot mode so underlying apps show through live!)
        if !livePassThroughVisual {
            ctx.saveGState()
            ctx.interpolationQuality = .none
            ctx.draw(snapshot.cgImage, in: bounds)
            ctx.restoreGState()
        }

        let phase = delegate.sessionPhase
        let activeGlobalRect: NSRect? = {
            if let sel = delegate.selectionGlobalRect {
                return sel
            }
            if phase == .detecting, let det = delegate.detectedRegion {
                return det.rect
            }
            return nil
        }()

        let localActiveRect: NSRect? = activeGlobalRect.flatMap { gRect in
            let inter = gRect.intersection(snapshot.screenFrame)
            return inter.isNull ? nil : localRect(fromGlobal: inter)
        }

        // 2. Translucent dimming mask outside selection/detected region
        ctx.saveGState()
        let maskPath = CGMutablePath()
        maskPath.addRect(bounds)
        if let hole = localActiveRect, hole.width > 0, hole.height > 0 {
            maskPath.addRect(hole)
        }
        ctx.setFillColor(prefs.maskNSColor.cgColor)
        ctx.addPath(maskPath)
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()

        // 3. Full-screen crosshair in `detecting` mode (if enabled in 截屏 -> 显示 -> 显示全屏十字线)
        let cursorGlobal = delegate.cursorGlobalPoint
        let cursorOnThisScreen = snapshot.screenFrame.contains(cursorGlobal)
        if phase == .detecting && cfg.showFullScreenCrosshair && cursorOnThisScreen {
            let localPt = CGPoint(
                x: cursorGlobal.x - snapshot.screenFrame.minX,
                y: cursorGlobal.y - snapshot.screenFrame.minY
            )
            ctx.saveGState()
            ctx.setStrokeColor(prefs.themeColor.withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(1.0)
            ctx.move(to: CGPoint(x: bounds.minX, y: localPt.y))
            ctx.addLine(to: CGPoint(x: bounds.maxX, y: localPt.y))
            ctx.move(to: CGPoint(x: localPt.x, y: bounds.minY))
            ctx.addLine(to: CGPoint(x: localPt.x, y: bounds.maxY))
            ctx.strokePath()
            ctx.restoreGState()
        }

        // 4. Annotations inside selection (rendered in an isolated transparency layer so path Eraser `.clear` reveals base screenshot!)
        if let selGlobal = delegate.selectionGlobalRect,
           !selGlobal.intersection(snapshot.screenFrame).isNull {
            let selLocal = localRect(fromGlobal: selGlobal)
            var allItems = delegate.annotations
            if let draft = delegate.draftAnnotation {
                allItems.append(draft)
            }

            if !allItems.isEmpty {
                ctx.saveGState()
                ctx.clip(to: selLocal)
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)

                for item in allItems {
                    if item.tool == .mosaic {
                        if videoMode {
                            // Live video redaction overlay (since underlying video frames move dynamically)
                            ctx.saveGState()
                            ctx.translateBy(x: selLocal.minX, y: selLocal.minY)
                            AnnotationRenderer.addMosaicClipPath(for: item, in: ctx)
                            ctx.clip()
                            ctx.setFillColor(NSColor(srgbRed: 0.14, green: 0.15, blue: 0.18, alpha: 0.92).cgColor)
                            ctx.fill(CGRect(origin: .zero, size: selLocal.size))
                            ctx.restoreGState()
                        } else {
                            let effectImg: CGImage?
                            switch item.style.mosaicEffect {
                            case .pixelate:
                                if cachedPixelatedBase == nil {
                                    cachedPixelatedBase = ImageCompositor.makePixelatedImage(
                                        from: snapshot.cgImage,
                                        pixelScale: max(10, item.style.mosaicIntensity * snapshot.scaleFactor)
                                    )
                                }
                                effectImg = cachedPixelatedBase
                            case .gaussianBlur:
                                if cachedBlurredBase == nil {
                                    cachedBlurredBase = ImageCompositor.makeBlurredImage(
                                        from: snapshot.cgImage,
                                        radius: max(8, item.style.mosaicIntensity * 0.9 * snapshot.scaleFactor)
                                    )
                                }
                                effectImg = cachedBlurredBase
                            }
                            if let filtered = effectImg {
                                ctx.saveGState()
                                ctx.translateBy(x: selLocal.minX, y: selLocal.minY)
                                AnnotationRenderer.addMosaicClipPath(for: item, in: ctx)
                                ctx.clip()
                                ctx.translateBy(x: -selLocal.minX, y: -selLocal.minY)
                                ctx.interpolationQuality = .none
                                ctx.draw(filtered, in: bounds)
                                ctx.restoreGState()
                            }
                        }
                    } else {
                        ctx.saveGState()
                        ctx.translateBy(x: selLocal.minX, y: selLocal.minY)
                        let isSel = (item.id == delegate.selectedAnnotationID)
                        AnnotationRenderer.drawVectorItem(item, in: ctx, isSelected: isSel)
                        ctx.restoreGState()
                    }
                }

                ctx.endTransparencyLayer()
                ctx.restoreGState()
            }

            // Live circular brush cursor preview ring when Eraser is active inside selection!
            if delegate.activeTool == .eraser && selGlobal.contains(cursorGlobal) {
                let d = AnnotationRenderer.eraserStrokeWidth(for: delegate.currentStyle)
                let localPt = CGPoint(
                    x: cursorGlobal.x - snapshot.screenFrame.minX,
                    y: cursorGlobal.y - snapshot.screenFrame.minY
                )
                let ringRect = CGRect(x: localPt.x - d * 0.5, y: localPt.y - d * 0.5, width: d, height: d)
                ctx.saveGState()
                ctx.clip(to: selLocal)
                ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.65).cgColor)
                ctx.setLineWidth(2.0)
                ctx.strokeEllipse(in: ringRect)
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
                ctx.setLineWidth(1.0)
                ctx.strokeEllipse(in: ringRect)
                ctx.restoreGState()
            }
        }

        // 5. Selection / Detected Region Border, Auxiliary Guides, 8 Handles & Size Badge
        if let rect = localActiveRect, rect.width >= 1, rect.height >= 1 {
            let bw = CGFloat(max(1, cfg.borderWidth))
            ctx.saveGState()
            let borderColor: NSColor = {
                if longShotMode {
                    // PixPin signature green frame for active scrolling long screenshot!
                    return NSColor(srgbRed: 0.16, green: 0.78, blue: 0.44, alpha: 1.0)
                }
                if videoMode {
                    if recState == .recording { return .systemRed }
                    if recState == .paused { return .systemYellow }
                }
                return prefs.themeColor
            }()
            ctx.setStrokeColor(borderColor.cgColor)
            ctx.setLineWidth(bw)
            // In live video / long-shot mode, draw the border strictly OUTSIDE `rect` so 0 border pixels intrude into captured frames!
            let strokeRect = livePassThroughVisual ? rect.insetBy(dx: -(bw * 0.5 + 0.5), dy: -(bw * 0.5 + 0.5)) : rect
            ctx.stroke(strokeRect)

            // Auxiliary dashed third/center guides while dragging selection (unless disabled)
            if phase == .selecting && !cfg.disableAuxiliaryLines && rect.width > 60 && rect.height > 60 {
                ctx.saveGState()
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
                ctx.setLineWidth(0.8)
                ctx.setLineDash(phase: 0, lengths: [4, 4])
                ctx.move(to: CGPoint(x: rect.midX, y: rect.minY))
                ctx.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
                ctx.move(to: CGPoint(x: rect.minX, y: rect.midY))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
                ctx.strokePath()
                ctx.restoreGState()
            }

            // 8 Circular Resize Handles (hidden during active video or long-shot capture!)
            if phase == .selected && cfg.showAnchors && delegate.activeTool == nil && !hideHandlesForLiveCapture {
                for handleRect in Self.handleRects(for: rect, size: 10.0) {
                    ctx.setFillColor(prefs.themeColor.cgColor)
                    ctx.fillEllipse(in: handleRect)
                    ctx.setStrokeColor(prefs.anchorBorderColor.cgColor)
                    ctx.setLineWidth(1.8)
                    ctx.strokeEllipse(in: handleRect)
                }
            }
            ctx.restoreGState()

            // Size & Window Label Badge
            let shouldShowBadge = !hideHandlesForLiveCapture && !(cfg.hide1x1Hint && rect.width <= 1.5 && rect.height <= 1.5 && phase == .detecting)
            if shouldShowBadge, let gRect = activeGlobalRect {
                drawSizeBadge(for: rect, globalRect: gRect, phase: phase, detectedLabel: delegate.detectedRegion?.label, in: ctx)
            }
        }

        // 6. 15x15 Pixel Magnifier Loupe (shown during static detecting or selecting)
        if !livePassThroughVisual && cursorOnThisScreen && (phase == .detecting || phase == .selecting) {
            MagnifierRenderer.draw(
                in: ctx,
                snapshot: snapshot,
                cursorGlobalPoint: cursorGlobal,
                selectionGlobalRect: delegate.selectionGlobalRect,
                prefs: prefs
            )
        }
    }

    private func drawSizeBadge(
        for localRect: NSRect,
        globalRect: NSRect,
        phase: SnipInteractionPhase,
        detectedLabel: String?,
        in ctx: CGContext
    ) {
        let w = Int(round(globalRect.width))
        let h = Int(round(globalRect.height))
        var text = "\(w) × \(h)  pt"
        if phase == .detecting, let lbl = detectedLabel, !lbl.isEmpty {
            let short = lbl.count > 28 ? String(lbl.prefix(28)) + "…" : lbl
            text += "  \(short)"
        }

        let ctFont = CoreTextRenderer.uiFont(prefs: prefs, scale: 0.92, weight: .medium, monospacedDigits: true)
        let textColor = NSColor.white.withAlphaComponent(0.95).cgColor
        guard let (line, metrics) = CoreTextRenderer.makeLine(text, font: ctFont, color: textColor) else {
            return
        }
        let badgeW = metrics.width + 16
        let badgeH = metrics.height + 8

        var bx = max(4, min(bounds.maxX - badgeW - 4, localRect.minX))
        var by = localRect.maxY + 8
        if by + badgeH > bounds.maxY - 4 {
            by = max(4, localRect.maxY - badgeH - 8)
            bx = max(4, localRect.minX + 8)
        }

        let badgeRect = CGRect(x: bx, y: by, width: badgeW, height: badgeH)
        let bgPath = CGPath(roundedRect: badgeRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(NSColor(srgbRed: 0.08, green: 0.085, blue: 0.10, alpha: 0.92).cgColor)
        ctx.addPath(bgPath)
        ctx.fillPath()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.24).cgColor)
        ctx.setLineWidth(1.0)
        ctx.addPath(bgPath)
        ctx.strokePath()
        ctx.restoreGState()

        CoreTextRenderer.drawPreparedLine(
            line,
            metrics: metrics,
            atBottomLeft: CGPoint(x: badgeRect.minX + 8, y: badgeRect.minY + 4),
            in: ctx
        )
    }

    public static func handleRects(for rect: NSRect, size: CGFloat = 8.0) -> [NSRect] {
        SnipResizeHandle.allCases.map { handleRect(for: $0, in: rect, size: size) }
    }

    public static func handleRect(for handle: SnipResizeHandle, in rect: NSRect, size: CGFloat = 8.0) -> NSRect {
        let half = size * 0.5
        let pt: CGPoint
        switch handle {
        case .topLeft:     pt = CGPoint(x: rect.minX, y: rect.maxY)
        case .top:         pt = CGPoint(x: rect.midX, y: rect.maxY)
        case .topRight:    pt = CGPoint(x: rect.maxX, y: rect.maxY)
        case .left:        pt = CGPoint(x: rect.minX, y: rect.midY)
        case .right:       pt = CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomLeft:  pt = CGPoint(x: rect.minX, y: rect.minY)
        case .bottom:      pt = CGPoint(x: rect.midX, y: rect.minY)
        case .bottomRight: pt = CGPoint(x: rect.maxX, y: rect.minY)
        }
        return NSRect(x: pt.x - half, y: pt.y - half, width: size, height: size)
    }

    public static func hitTestHandle(at point: NSPoint, in rect: NSRect, tolerance: CGFloat = 12.0) -> SnipResizeHandle? {
        for h in SnipResizeHandle.allCases {
            if handleRect(for: h, in: rect, size: tolerance).contains(point) {
                return h
            }
        }
        return nil
    }

    // MARK: - Mouse & Keyboard Events

    public override func mouseEntered(with event: NSEvent) {
        if !hasActiveTextEditor, window?.isKeyWindow == false {
            window?.makeKey()
            window?.makeFirstResponder(self)
        }
        delegate?.canvasDidMoveMouse(to: globalPoint(from: event), on: snapshot)
    }

    public override func mouseMoved(with event: NSEvent) {
        delegate?.canvasDidMoveMouse(to: globalPoint(from: event), on: snapshot)
    }

    public override func mouseDown(with event: NSEvent) {
        if inlineTextField != nil {
            commitInlineTextIfNeeded()
        }
        window?.makeKey()
        window?.makeFirstResponder(self)
        delegate?.canvasDidMouseDown(
            at: globalPoint(from: event),
            flags: event.modifierFlags,
            clickCount: event.clickCount,
            on: snapshot
        )
    }

    public override func mouseDragged(with event: NSEvent) {
        delegate?.canvasDidMouseDrag(to: globalPoint(from: event), flags: event.modifierFlags, on: snapshot)
    }

    public override func mouseUp(with event: NSEvent) {
        delegate?.canvasDidMouseUp(at: globalPoint(from: event), flags: event.modifierFlags, on: snapshot)
    }

    public override func rightMouseDown(with event: NSEvent) {
        if inlineTextField != nil {
            commitInlineTextIfNeeded()
            return
        }
        delegate?.canvasDidRightMouseDown(at: globalPoint(from: event), on: snapshot)
    }

    public override func otherMouseDown(with event: NSEvent) {
        delegate?.canvasDidMiddleMouseDown(at: globalPoint(from: event), on: snapshot)
    }

    public override func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas {
            // Ignore trackpad inertial coasting and step smoothly every 18pt of intentional finger scroll
            if event.momentumPhase != [] { return }
            if event.phase == .began || event.phase == .ended || event.phase == .cancelled {
                if event.phase != .began {
                    preciseScrollAccumulator = 0.0
                    return
                }
                preciseScrollAccumulator = 0.0
            }
            preciseScrollAccumulator += event.scrollingDeltaY
            let stepThreshold: CGFloat = 18.0
            guard abs(preciseScrollAccumulator) >= stepThreshold else { return }
            let stepDelta: CGFloat = preciseScrollAccumulator > 0 ? 1.0 : -1.0
            preciseScrollAccumulator = 0.0
            delegate?.canvasDidScrollWheel(deltaY: stepDelta, at: globalPoint(from: event), on: snapshot)
            return
        }

        let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.deltaY
        guard abs(delta) > 0.05 else { return }
        delegate?.canvasDidScrollWheel(deltaY: delta, at: globalPoint(from: event), on: snapshot)
    }

    public override func keyDown(with event: NSEvent) {
        if inlineTextField != nil { return }
        delegate?.canvasDidKeyDown(event: event, on: snapshot)
    }

    public override func flagsChanged(with event: NSEvent) {
        if inlineTextField != nil { return }
        delegate?.canvasDidFlagsChanged(event: event, on: snapshot)
    }
}
