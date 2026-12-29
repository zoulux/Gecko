import AppKit
import Combine
import SwiftUI

/// Primary toolbar slots matching Snipaste macOS screenshot 1:1:
/// [形状(矩形/椭圆/序号)] [折线/箭头] [画笔] [记号笔] [马赛克] [T文字] [橡皮擦] | [撤销] [重做] | [OCR] [✕取消] [📌贴图] [💾保存] [❐复制]
public enum SnipToolbarSlot: CaseIterable {
    case shapes     // Rectangle / Ellipse / Counter
    case lineArrow  // Arrow / Line
    case pencil
    case marker
    case mosaic
    case text
    case eraser
}

@MainActor
public final class SnipToolbarViewModel: ObservableObject {
    @Published public var activeTool: AnnotationToolType? = nil
    @Published public var lastShapeSubTool: AnnotationToolType = .rectangle
    @Published public var lastLineSubTool: AnnotationToolType = .arrow
    private var isSwitchingToolInternal: Bool = false
    private var perToolStyles: [AnnotationToolType: AnnotationStyle] = {
        var map: [AnnotationToolType: AnnotationStyle] = [:]
        for tool in AnnotationToolType.allCases {
            map[tool] = SnipToolbarViewModel.defaultStyle(for: tool)
        }
        return map
    }()

    /// Active tool's style; mutating `style` (e.g. choosing `2px / 4px / 8px`, scrolling wheel, or changing color)
    /// updates ONLY the currently active tool's stored style so every tool maintains independent stroke width & settings!
    @Published public var style: AnnotationStyle = SnipToolbarViewModel.defaultStyle(for: .rectangle) {
        didSet {
            if !isSwitchingToolInternal, let current = activeTool {
                perToolStyles[current] = style
            }
        }
    }

    @Published public var canUndo: Bool = false
    @Published public var canRedo: Bool = false
    /// When `true`, displays the embedded Video Recording toolbar directly underneath the primary screenshot toolbar
    /// without jumping pages or disabling any annotation tools!
    @Published public var isRecordingBarVisible: Bool = false
    /// When `true`, displays the embedded Long Screenshot (scrolling stitch) toolbar directly underneath Row 1!
    @Published public var isLongShotBarVisible: Bool = false
    /// Set to `false` for floating Pin secondary annotation toolbars (where screen recording / long-shot don't apply).
    @Published public var allowsScreenRecording: Bool = true
    /// Automatically set to `true` when docked above the selection (or inside bottom-right of a full-screen selection)
    /// so primary Row 1 hugs the selection edge and secondary sub-bars unfold UPWARD without pre-reserving empty space!
    @Published public var isDockedAboveSelection: Bool = false

    public var onToolSelected: ((AnnotationToolType?) -> Void)?
    public var onStyleChanged: ((AnnotationStyle) -> Void)?
    public var onUndo: (() -> Void)?
    public var onRedo: (() -> Void)?
    public var onLongShot: (() -> Void)?
    public var onRecord: (() -> Void)?
    public var onOCR: (() -> Void)?
    public var onPin: (() -> Void)?
    public var onSave: (() -> Void)?
    public var onCancel: (() -> Void)?
    public var onConfirmCopy: (() -> Void)?

    public init() {}

    /// Snipaste-aligned independent factory defaults per tool (`2px` / `4px` / `8px` presets).
    public static func defaultStyle(for tool: AnnotationToolType) -> AnnotationStyle {
        switch tool {
        case .rectangle:
            return AnnotationStyle(colorHex: "#EF4444", lineWidth: 2.0, isFilled: false)
        case .ellipse:
            return AnnotationStyle(colorHex: "#EF4444", lineWidth: 2.0, isFilled: false)
        case .counter:
            return AnnotationStyle(colorHex: "#EF4444", lineWidth: 4.0)
        case .arrow:
            return AnnotationStyle(colorHex: "#EF4444", lineWidth: 4.0)
        case .line:
            return AnnotationStyle(colorHex: "#EF4444", lineWidth: 2.0)
        case .pencil:
            return AnnotationStyle(colorHex: "#EF4444", lineWidth: 2.0)
        case .marker:
            return AnnotationStyle(colorHex: "#EAB308", lineWidth: 8.0)
        case .mosaic:
            return AnnotationStyle(colorHex: "#EF4444", lineWidth: 8.0, mosaicEffect: .pixelate, mosaicAreaMode: .brush, mosaicIntensity: 16.0)
        case .text:
            return AnnotationStyle(colorHex: "#EF4444", lineWidth: 2.0, fontSize: 18.0)
        case .eraser:
            return AnnotationStyle(colorHex: "#FFFFFF", lineWidth: 8.0)
        }
    }

    public func storedStyle(for tool: AnnotationToolType) -> AnnotationStyle {
        perToolStyles[tool] ?? Self.defaultStyle(for: tool)
    }

    private func switchActiveTool(to nextTool: AnnotationToolType?) {
        if let prev = activeTool {
            perToolStyles[prev] = style
        }
        isSwitchingToolInternal = true
        activeTool = nextTool
        if let t = nextTool {
            style = perToolStyles[t] ?? Self.defaultStyle(for: t)
        }
        isSwitchingToolInternal = false
    }

    public func isSlotActive(_ slot: SnipToolbarSlot) -> Bool {
        guard let current = activeTool else { return false }
        switch slot {
        case .shapes:    return current == .rectangle || current == .ellipse || current == .counter
        case .lineArrow: return current == .arrow || current == .line
        case .pencil:    return current == .pencil
        case .marker:    return current == .marker
        case .mosaic:    return current == .mosaic
        case .text:      return current == .text
        case .eraser:    return current == .eraser
        }
    }

    public func selectSlot(_ slot: SnipToolbarSlot) {
        if isSlotActive(slot) {
            switchActiveTool(to: nil)
        } else {
            let target: AnnotationToolType
            switch slot {
            case .shapes:    target = lastShapeSubTool
            case .lineArrow: target = lastLineSubTool
            case .pencil:    target = .pencil
            case .marker:    target = .marker
            case .mosaic:    target = .mosaic
            case .text:      target = .text
            case .eraser:    target = .eraser
            }
            switchActiveTool(to: target)
        }
        onToolSelected?(activeTool)
    }

    public func selectSubTool(_ subTool: AnnotationToolType) {
        if subTool == .rectangle || subTool == .ellipse || subTool == .counter {
            lastShapeSubTool = subTool
        } else if subTool == .arrow || subTool == .line {
            lastLineSubTool = subTool
        }
        switchActiveTool(to: subTool)
        onToolSelected?(activeTool)
    }

    /// Directly selects (or toggles off if already active) a specific tool—used for custom In-App Tool Shortcuts.
    public func activateOrToggleTool(_ tool: AnnotationToolType) {
        if activeTool == tool {
            switchActiveTool(to: nil)
            onToolSelected?(nil)
        } else {
            selectSubTool(tool)
        }
    }

    /// Snipaste `Tab` key behavior when a paired tool is active:
    /// - Rectangle ⇄ Ellipse
    /// - Arrow ⇄ Line
    /// - Mosaic ⇄ Gaussian Blur
    @discardableResult
    public func togglePairedSubTool() -> Bool {
        guard let current = activeTool else { return false }
        switch current {
        case .rectangle:
            selectSubTool(.ellipse)
            return true
        case .ellipse, .counter:
            selectSubTool(.rectangle)
            return true
        case .arrow:
            selectSubTool(.line)
            return true
        case .line:
            selectSubTool(.arrow)
            return true
        case .mosaic:
            style.mosaicEffect = (style.mosaicEffect == .pixelate) ? .gaussianBlur : .pixelate
            onStyleChanged?(style)
            return true
        default:
            return false
        }
    }

    public func clearActiveDrawingTool() {
        switchActiveTool(to: nil)
        onToolSelected?(nil)
    }

    public func adjustSizeByScroll(delta: CGFloat) {
        guard let tool = activeTool else { return }
        let step: CGFloat = delta > 0 ? 1.0 : -1.0
        if tool == .text {
            style.fontSize = max(10.0, min(72.0, style.fontSize + step * 2.0))
        } else if tool == .mosaic {
            style.lineWidth = max(1.0, min(20.0, style.lineWidth + step))
            style.mosaicIntensity = max(6.0, min(40.0, style.mosaicIntensity + step * 1.5))
        } else {
            style.lineWidth = max(1.0, min(28.0, style.lineWidth + step))
        }
        onStyleChanged?(style)
    }
}

/// Bridges macOS `NSColorPanel` cleanly without bloating the toolbar layout with a wide `NSColorWell`.
@MainActor
final class ToolbarColorPanelBridge: NSObject {
    static let shared = ToolbarColorPanelBridge()
    private var onColorPicked: ((NSColor) -> Void)?

    func open(initialColor: NSColor, onPicked: @escaping (NSColor) -> Void) {
        self.onColorPicked = onPicked
        let panel = NSColorPanel.shared
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 16)
        panel.showsAlpha = false
        panel.color = initialColor
        panel.setTarget(self)
        panel.setAction(#selector(colorDidChange(_:)))
        panel.orderFrontRegardless()
    }

    @objc private func colorDidChange(_ sender: NSColorPanel) {
        onColorPicked?(sender.color)
    }
}

/// Crisp monochrome toolbar glyphs combining native Apple SF Symbols (for Pin / OCR / Undo / Redo)
/// and precision vector icons matching Snipaste macOS.
struct SnipasteGlyphIcon: View {
    enum Glyph {
        case shapes, lineArrow, pencil, marker, mosaic, text, eraser
        case undo, redo
        case longShot, record, ocr, cancel, pin, save, copy
    }

    let glyph: Glyph

    var body: some View {
        switch glyph {
        case .pin:
            // Crisp outline/filled Apple pushpin tilted 45° (head top-right, needle bottom-left)
            Image(systemName: "pin")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(.white)
                .rotationEffect(.degrees(45))
                .frame(width: 16, height: 16)

        case .longShot:
            Image(systemName: "arrow.up.and.down.text.horizontal")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white)
                .frame(width: 16, height: 16)

        case .record:
            Image(systemName: "video")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.white)
                .frame(width: 16, height: 16)

        case .ocr:
            Image(systemName: "text.viewfinder")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundColor(.white)
                .frame(width: 16, height: 16)

        case .undo:
            Image(systemName: "arrow.uturn.backward")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 16, height: 16)

        case .redo:
            Image(systemName: "arrow.uturn.forward")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 16, height: 16)

        default:
            canvasGlyphView
        }
    }

    private var canvasGlyphView: some View {
        Canvas { ctx, _ in
            let stroke = StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round)
            let fg = GraphicsContext.Shading.color(.white)

            switch glyph {
            case .shapes:
                let rect = CGRect(x: 2.5, y: 3.0, width: 9.5, height: 7.5)
                ctx.stroke(Path(roundedRect: rect, cornerRadius: 1.2), with: fg, style: stroke)
                let oval = CGRect(x: 7.5, y: 7.5, width: 6.5, height: 5.5)
                ctx.fill(Path(ellipseIn: oval), with: .color(Color(red: 0.16, green: 0.17, blue: 0.19)))
                ctx.stroke(Path(ellipseIn: oval), with: fg, style: stroke)

            case .lineArrow:
                var p = Path()
                p.move(to: CGPoint(x: 2.5, y: 12.0))
                p.addLine(to: CGPoint(x: 6.3, y: 8.2))
                p.addLine(to: CGPoint(x: 8.8, y: 10.4))
                p.addLine(to: CGPoint(x: 13.5, y: 5.0))
                ctx.stroke(p, with: fg, style: stroke)
                var head = Path()
                head.move(to: CGPoint(x: 10.5, y: 5.0))
                head.addLine(to: CGPoint(x: 13.5, y: 5.0))
                head.addLine(to: CGPoint(x: 13.5, y: 8.0))
                ctx.stroke(head, with: fg, style: stroke)

            case .pencil:
                // Snipaste 1:1 45° Pencil: sharp cone nib at bottom-left, hollow shaft with collar, solid rounded eraser cap at top-right
                let invSqrt2: CGFloat = 0.70710678
                func pt(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
                    CGPoint(
                        x: 2.1 + (u + v) * invSqrt2,
                        y: 13.9 + (-u + v) * invSqrt2
                    )
                }
                var shaft = Path()
                shaft.move(to: pt(0.0, 0.0))
                shaft.addLine(to: pt(3.5, -1.68))
                shaft.addLine(to: pt(10.4, -1.68))
                shaft.addLine(to: pt(10.4, 1.68))
                shaft.addLine(to: pt(3.5, 1.68))
                shaft.closeSubpath()
                ctx.stroke(shaft, with: fg, style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))

                // Collar line separating wood cone from pencil barrel
                var collar = Path()
                collar.move(to: pt(3.45, -1.55))
                collar.addLine(to: pt(3.45, 1.55))
                ctx.stroke(collar, with: fg, style: StrokeStyle(lineWidth: 1.15, lineCap: .butt))

                // Solid graphite point tip
                var lead = Path()
                lead.move(to: pt(0.0, 0.0))
                lead.addLine(to: pt(1.5, -0.72))
                lead.addLine(to: pt(1.5, 0.72))
                lead.closeSubpath()
                ctx.fill(lead, with: fg)

                // Solid rounded eraser cap at top-right (separated by a clean gap)
                var cap = Path()
                cap.move(to: pt(12.1, -1.78))
                cap.addLine(to: pt(13.9, -1.78))
                cap.addQuadCurve(to: pt(14.7, -0.95), control: pt(14.7, -1.78))
                cap.addLine(to: pt(14.7, 0.95))
                cap.addQuadCurve(to: pt(13.9, 1.78), control: pt(14.7, 1.78))
                cap.addLine(to: pt(12.1, 1.78))
                cap.closeSubpath()
                ctx.fill(cap, with: fg)

            case .marker:
                // Snipaste 1:1 45° Highlighter / Marker Pen: solid angled chisel felt nib + tapered nozzle + flared double-banded barrel
                let invSqrt2: CGFloat = 0.70710678
                func mpt(_ u: CGFloat, _ v: CGFloat) -> CGPoint {
                    CGPoint(
                        x: 2.1 + (u + v) * invSqrt2,
                        y: 13.9 + (-u + v) * invSqrt2
                    )
                }
                // 1. Solid beveled chisel felt tip at bottom-left
                var nib = Path()
                nib.move(to: mpt(0.15, -0.82))
                nib.addLine(to: mpt(1.35, 1.15))
                nib.addLine(to: mpt(3.15, 1.15))
                nib.addLine(to: mpt(3.15, -1.15))
                nib.closeSubpath()
                ctx.fill(nib, with: fg)

                // 2. Tapered nozzle flaring out into wide highlighter barrel with subtle open rim at top-right
                var barrel = Path()
                barrel.move(to: mpt(13.8, -3.15))
                barrel.addLine(to: mpt(12.5, -2.75))
                barrel.addLine(to: mpt(8.2, -2.75))
                barrel.addLine(to: mpt(4.5, -1.48))
                barrel.addLine(to: mpt(3.15, -1.42))
                barrel.addLine(to: mpt(3.15, 1.42))
                barrel.addLine(to: mpt(4.5, 1.48))
                barrel.addLine(to: mpt(8.2, 2.75))
                barrel.addLine(to: mpt(12.5, 2.75))
                barrel.addLine(to: mpt(13.8, 3.15))
                ctx.stroke(barrel, with: fg, style: StrokeStyle(lineWidth: 1.32, lineCap: .round, lineJoin: .round))

                // 3. Two crisp diagonal collar bands across the upper highlighter barrel
                var bands = Path()
                bands.move(to: mpt(8.35, -2.65))
                bands.addLine(to: mpt(8.35, 2.65))
                bands.move(to: mpt(11.6, -2.65))
                bands.addLine(to: mpt(11.6, 2.65))
                ctx.stroke(bands, with: fg, style: StrokeStyle(lineWidth: 1.25, lineCap: .butt))

            case .mosaic:
                let outer = CGRect(x: 3.0, y: 3.0, width: 10.5, height: 10.5)
                ctx.stroke(Path(roundedRect: outer, cornerRadius: 1.2), with: fg, style: StrokeStyle(lineWidth: 1.3))
                let half = outer.width * 0.5
                ctx.fill(Path(CGRect(x: outer.minX + half, y: outer.minY, width: half, height: half)), with: fg)
                ctx.fill(Path(CGRect(x: outer.minX, y: outer.minY + half, width: half, height: half)), with: fg)

            case .text:
                var t = Path()
                t.move(to: CGPoint(x: 3.5, y: 3.2))
                t.addLine(to: CGPoint(x: 12.5, y: 3.2))
                t.move(to: CGPoint(x: 8.0, y: 3.2))
                t.addLine(to: CGPoint(x: 8.0, y: 13.2))
                ctx.stroke(t, with: fg, style: StrokeStyle(lineWidth: 1.7, lineCap: .round))

            case .eraser:
                var outline = Path()
                outline.move(to: CGPoint(x: 2.8, y: 9.8))
                outline.addLine(to: CGPoint(x: 9.6, y: 3.0))
                outline.addLine(to: CGPoint(x: 13.4, y: 6.8))
                outline.addLine(to: CGPoint(x: 6.6, y: 13.6))
                outline.closeSubpath()
                ctx.stroke(outline, with: fg, style: stroke)
                var upperHalf = Path()
                upperHalf.move(to: CGPoint(x: 6.2, y: 6.4))
                upperHalf.addLine(to: CGPoint(x: 9.6, y: 3.0))
                upperHalf.addLine(to: CGPoint(x: 13.4, y: 6.8))
                upperHalf.addLine(to: CGPoint(x: 10.0, y: 10.2))
                upperHalf.closeSubpath()
                ctx.fill(upperHalf, with: fg)

            case .cancel:
                var x = Path()
                x.move(to: CGPoint(x: 4.2, y: 4.2)); x.addLine(to: CGPoint(x: 11.8, y: 11.8))
                x.move(to: CGPoint(x: 11.8, y: 4.2)); x.addLine(to: CGPoint(x: 4.2, y: 11.8))
                ctx.stroke(x, with: fg, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))

            case .save:
                var disk = Path()
                disk.move(to: CGPoint(x: 3.0, y: 2.8))
                disk.addLine(to: CGPoint(x: 11.2, y: 2.8))
                disk.addLine(to: CGPoint(x: 13.2, y: 4.8))
                disk.addLine(to: CGPoint(x: 13.2, y: 13.2))
                disk.addLine(to: CGPoint(x: 3.0, y: 13.2))
                disk.closeSubpath()
                ctx.stroke(disk, with: fg, style: stroke)
                ctx.stroke(Path(CGRect(x: 5.4, y: 2.8, width: 4.6, height: 3.4)), with: fg, style: StrokeStyle(lineWidth: 1.2))
                ctx.fill(Path(CGRect(x: 5.0, y: 8.4, width: 6.2, height: 4.8)), with: fg)

            case .copy:
                let back = CGRect(x: 5.4, y: 2.6, width: 7.6, height: 9.0)
                ctx.stroke(Path(roundedRect: back, cornerRadius: 1.2), with: fg, style: StrokeStyle(lineWidth: 1.3))
                let front = CGRect(x: 3.0, y: 4.6, width: 7.6, height: 9.0)
                ctx.fill(Path(roundedRect: front, cornerRadius: 1.2), with: .color(Color(red: 0.16, green: 0.17, blue: 0.19)))
                ctx.stroke(Path(roundedRect: front, cornerRadius: 1.2), with: fg, style: StrokeStyle(lineWidth: 1.35))

            case .pin, .longShot, .record, .ocr, .undo, .redo:
                break
            }
        }
        .frame(width: 16, height: 16)
    }
}

struct SnipToolbarSwiftUIView: View {
    @ObservedObject var vm: SnipToolbarViewModel
    @ObservedObject private var recordingHUD = RecordingSessionController.shared.hudVM
    @ObservedObject private var longShotVM = LongScreenshotController.shared.vm
    @ObservedObject private var prefs = AppPreferences.shared

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if vm.isDockedAboveSelection {
                secondarySubBars
                primaryToolbarRow
            } else {
                primaryToolbarRow
                secondarySubBars
            }
        }
        // Padding inside transparent NSPanel so borders & drop shadows are NEVER clipped!
        .padding(8)
        .fixedSize(horizontal: true, vertical: true)
    }

    @ViewBuilder
    private var primaryToolbarRow: some View {
        // Row 1: Primary Snipaste Toolbar
        // [形状] [折线/箭头] [画笔] [记号笔] [马赛克] [T文字] [橡皮擦] | [↶] [↷] | [长截图] [录屏] [OCR] [✕] [📌] [💾] [❐]
        HStack(spacing: 4) {
            slotButton(.shapes, glyph: .shapes, help: slotTooltip(tr("矩形 / 椭圆 / 序号 (Tab 切换)", "Rectangle / Ellipse / Counter (Tab)"), tool: vm.lastShapeSubTool))
            slotButton(.lineArrow, glyph: .lineArrow, help: slotTooltip(tr("折线 / 箭头 (Tab 切换)", "Line / Arrow (Tab)"), tool: vm.lastLineSubTool))
            slotButton(.pencil, glyph: .pencil, help: slotTooltip(tr("画笔", "Pencil"), tool: .pencil))
            slotButton(.marker, glyph: .marker, help: slotTooltip(tr("记号笔", "Marker pen"), tool: .marker))
            slotButton(.mosaic, glyph: .mosaic, help: slotTooltip(tr("马赛克 / 高斯模糊 (Tab 切换)", "Mosaic / Blur (Tab)"), tool: .mosaic))
            slotButton(.text, glyph: .text, help: slotTooltip(tr("文本", "Text"), tool: .text))
            slotButton(.eraser, glyph: .eraser, help: slotTooltip(tr("橡皮擦", "Eraser"), tool: .eraser))

            toolbarDivider

            actionGlyphButton(.undo, help: tr("撤销 (⌘Z)", "Undo (⌘Z)"), enabled: vm.canUndo) { vm.onUndo?() }
            actionGlyphButton(.redo, help: tr("重做 (⇧⌘Z)", "Redo (⇧⌘Z)"), enabled: vm.canRedo) { vm.onRedo?() }

            toolbarDivider

            if vm.allowsScreenRecording && prefs.config.enableLongScreenshot {
                actionGlyphButton(
                    .longShot,
                    help: tr("长截图 / 滚动截屏 (L)", "Long / Scrolling Screenshot (L)"),
                    isActive: vm.isLongShotBarVisible
                ) { vm.onLongShot?() }
            }

            if vm.allowsScreenRecording && prefs.config.enableVideoRecording {
                actionGlyphButton(
                    .record,
                    help: tr("展开/收起视频与 GIF 录制栏 (G)", "Toggle Video / GIF Recording Bar (G)"),
                    isActive: vm.isRecordingBarVisible
                ) { vm.onRecord?() }
            }

            if prefs.config.enableOCR {
                actionGlyphButton(.ocr, help: tr("文字 / 二维码识别 (⌘O)", "Extract Text & QR Code (⌘O)")) { vm.onOCR?() }
            }
            actionGlyphButton(.cancel, help: tr("退出截屏 (Esc)", "Exit Snip (Esc)")) { vm.onCancel?() }
            actionGlyphButton(.pin, help: tr("贴到屏幕 (⌘T / F3)", "Pin to Screen (⌘T / F3)")) { vm.onPin?() }
            actionGlyphButton(.save, help: tr("保存图片 (⌘S) / 快捷保存 (⇧⌘S)", "Save Image (⌘S) / Quick Save (⇧⌘S)")) { vm.onSave?() }
            actionGlyphButton(.copy, help: tr("复制到剪贴板 (⌘C / Enter)", "Copy to Clipboard (⌘C / Enter)")) { vm.onConfirmCopy?() }
        }
        .padding(.horizontal, 9)
        .frame(height: 36)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(red: 0.16, green: 0.165, blue: 0.18).opacity(0.96))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.white.opacity(0.15), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.40), radius: 5, x: 0, y: 2)
        .fixedSize(horizontal: true, vertical: true)
    }

    @ViewBuilder
    private var secondarySubBars: some View {
        // Secondary Style Sub-bar (never wraps or clips!)
        if let tool = vm.activeTool {
            HStack(spacing: 8) {
                if tool == .eraser {
                    Text(tr("橡皮擦", "Eraser"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.85))
                        .fixedSize()
                } else if tool == .rectangle || tool == .ellipse || tool == .counter {
                    HStack(spacing: 4) {
                        subToolChip(tr("矩形", "Rect"), type: .rectangle)
                        subToolChip(tr("椭圆", "Oval"), type: .ellipse)
                        subToolChip(tr("序号", "Count"), type: .counter)
                    }
                    .fixedSize()

                    if tool != .counter {
                        Button {
                            vm.style.isFilled.toggle()
                            vm.onStyleChanged?(vm.style)
                        } label: {
                            Text(vm.style.isFilled ? tr("实心", "Fill") : tr("空心", "Stroke"))
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(vm.style.isFilled ? Color.accentColor.opacity(0.35) : Color.white.opacity(0.12))
                                )
                                .foregroundColor(.white)
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                    }
                } else if tool == .arrow || tool == .line {
                    HStack(spacing: 4) {
                        subToolChip(tr("箭头", "Arrow"), type: .arrow)
                        subToolChip(tr("直线", "Line"), type: .line)
                    }
                    .fixedSize()
                } else if tool == .mosaic {
                    HStack(spacing: 4) {
                        mosaicEffectChip(tr("马赛克", "Mosaic"), mode: .pixelate)
                        mosaicEffectChip(tr("模糊", "Blur"), mode: .gaussianBlur)
                    }
                    .fixedSize()

                    toolbarDivider

                    HStack(spacing: 4) {
                        mosaicAreaChip(tr("涂抹", "Brush"), area: .brush)
                        mosaicAreaChip(tr("矩形", "Rect"), area: .rectangle)
                    }
                    .fixedSize()
                }

                toolbarDivider

                // Stroke width / Font size controls
                if tool == .text {
                    HStack(spacing: 6) {
                        Text(tr("字号 \(Int(vm.style.fontSize))", "Size \(Int(vm.style.fontSize))"))
                            .font(.system(size: 11.5, design: .monospaced))
                            .lineLimit(1)
                            .foregroundColor(.white.opacity(0.88))
                            .fixedSize()
                        Slider(
                            value: Binding(
                                get: { Double(vm.style.fontSize) },
                                set: { vm.style.fontSize = CGFloat($0); vm.onStyleChanged?(vm.style) }
                            ),
                            in: 10...64
                        )
                        .frame(width: 84)
                        .controlSize(.mini)
                    }
                    .fixedSize()
                } else {
                    HStack(spacing: 5) {
                        ForEach([2.0, 4.0, 8.0], id: \.self) { preset in
                            let isHit = abs(vm.style.lineWidth - preset) < 0.45
                            Circle()
                                .fill(isHit ? Color.white : Color.white.opacity(0.42))
                                .frame(width: preset + 4, height: preset + 4)
                                .frame(width: 16, height: 16)
                                .background(
                                    Circle().fill(isHit ? Color.white.opacity(0.18) : Color.clear)
                                )
                                .contentShape(Rectangle())
                                .help("\(Int(preset))px")
                                .onTapGesture {
                                    vm.style.lineWidth = preset
                                    vm.onStyleChanged?(vm.style)
                                }
                        }
                        Text("\(Int(vm.style.lineWidth))px")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .lineLimit(1)
                            .foregroundColor(.white.opacity(0.76))
                            .frame(minWidth: 28, alignment: .trailing)
                            .fixedSize()
                    }
                    .fixedSize()
                }

                // Color Palette + Compact Custom Rainbow Swatch (hidden for Mosaic & Eraser)
                if tool != .mosaic && tool != .eraser {
                    toolbarDivider
                    HStack(spacing: 4.5) {
                        ForEach(AnnotationStyle.presetPaletteHexes, id: \.self) { hex in
                            let isCurr = vm.style.colorHex.uppercased() == hex.uppercased()
                            RoundedRectangle(cornerRadius: 3.5)
                                .fill(Color(nsColor: NSColor.fromHex(hex) ?? .red))
                                .frame(width: 16, height: 16)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 3.5)
                                        .stroke(isCurr ? Color.white : Color.white.opacity(0.25), lineWidth: isCurr ? 2 : 0.8)
                                )
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    vm.style.colorHex = hex
                                    vm.onStyleChanged?(vm.style)
                                }
                        }

                        // Compact 16x16 rainbow custom color picker trigger
                        Button {
                            ToolbarColorPanelBridge.shared.open(initialColor: vm.style.nsColor) { picked in
                                vm.style.colorHex = picked.hexString
                                vm.onStyleChanged?(vm.style)
                            }
                        } label: {
                            AngularGradient(
                                gradient: Gradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red]),
                                center: .center
                            )
                            .frame(width: 16, height: 16)
                            .clipShape(RoundedRectangle(cornerRadius: 3.5))
                            .overlay(
                                RoundedRectangle(cornerRadius: 3.5)
                                    .stroke(Color.white.opacity(0.55), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .help(tr("自定义颜色...", "Custom color..."))
                    }
                    .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(red: 0.16, green: 0.165, blue: 0.18).opacity(0.96))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.white.opacity(0.15), lineWidth: 1)
                    )
            )
            .shadow(color: .black.opacity(0.35), radius: 5, x: 0, y: 2)
            .fixedSize(horizontal: true, vertical: true)
        }

        // Embedded Video Recording Toolbar
        if vm.isRecordingBarVisible && vm.allowsScreenRecording && prefs.config.enableVideoRecording {
            EmbeddedVideoToolbarRow(
                hudVM: recordingHUD,
                hasActiveDrawingTool: vm.activeTool != nil,
                onSwitchToWindowInteraction: {
                    vm.clearActiveDrawingTool()
                }
            )
        }

        // Embedded Long Screenshot (Scrolling Capture) Toolbar
        if vm.isLongShotBarVisible && vm.allowsScreenRecording && prefs.config.enableLongScreenshot {
            EmbeddedLongShotToolbarRow(vm: longShotVM)
        }
    }

    private func slotTooltip(_ base: String, tool: AnnotationToolType) -> String {
        let hk = prefs.hotkey(for: tool)
        guard hk.isEnabled else { return base }
        return "\(base) (\(hk.displayString))"
    }

    private func slotButton(_ slot: SnipToolbarSlot, glyph: SnipasteGlyphIcon.Glyph, help: String) -> some View {
        let active = vm.isSlotActive(slot)
        return Button {
            vm.selectSlot(slot)
        } label: {
            SnipasteGlyphIcon(glyph: glyph)
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(active ? Color.white.opacity(0.20) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func actionGlyphButton(
        _ glyph: SnipasteGlyphIcon.Glyph,
        help: String,
        enabled: Bool = true,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            SnipasteGlyphIcon(glyph: glyph)
                .opacity(enabled ? 0.94 : 0.30)
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(isActive ? Color.white.opacity(0.22) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
    }

    private func subToolChip(_ title: String, type: AnnotationToolType) -> some View {
        let selected = vm.activeTool == type
        return Button {
            vm.selectSubTool(type)
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 4).fill(selected ? Color.accentColor : Color.white.opacity(0.10)))
                .foregroundColor(.white)
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private func mosaicEffectChip(_ title: String, mode: MosaicEffectMode) -> some View {
        let selected = vm.style.mosaicEffect == mode
        return Button {
            vm.style.mosaicEffect = mode
            vm.onStyleChanged?(vm.style)
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 4).fill(selected ? Color.accentColor : Color.white.opacity(0.10)))
                .foregroundColor(.white)
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private func mosaicAreaChip(_ title: String, area: MosaicAreaMode) -> some View {
        let selected = vm.style.mosaicAreaMode == area
        return Button {
            vm.style.mosaicAreaMode = area
            vm.onStyleChanged?(vm.style)
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 4).fill(selected ? Color.accentColor : Color.white.opacity(0.10)))
                .foregroundColor(.white)
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private var toolbarDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.22))
            .frame(width: 1, height: 15)
            .padding(.horizontal, 2)
    }
}

/// Automatically notifies `SnipToolbarWindow` whenever SwiftUI's intrinsic content size updates
/// (e.g., expanding from 1 row to 2 rows when a drawing tool is clicked), preventing clipping!
final class AutoSizingToolbarHostingView: NSHostingView<SnipToolbarSwiftUIView> {
    var onIntrinsicSizeChanged: ((NSSize) -> Void)?
    private var lastReportedSize: NSSize = .zero

    override func layout() {
        super.layout()
        let fit = fittingSize
        if abs(fit.width - lastReportedSize.width) > 0.5 || abs(fit.height - lastReportedSize.height) > 0.5 {
            lastReportedSize = fit
            onIntrinsicSizeChanged?(fit)
        }
    }
}

@MainActor
public final class SnipToolbarWindow: NSPanel {
    public let viewModel: SnipToolbarViewModel
    private let hostingView: AutoSizingToolbarHostingView
    private var lastAnchorRect: NSRect?
    private var lastScreenFrame: NSRect?
    private var isApplyingPosition: Bool = false

    public init(viewModel: SnipToolbarViewModel) {
        self.viewModel = viewModel
        self.hostingView = AutoSizingToolbarHostingView(rootView: SnipToolbarSwiftUIView(vm: viewModel))
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 96),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        // Sits above SnipOverlayWindow (.statusBar + 10) while remaining excludable from ScreenCaptureKit!
        self.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 12)
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        self.isReleasedWhenClosed = false
        if #available(macOS 13.0, *) {
            self.hostingView.sizingOptions = [.intrinsicContentSize]
        }
        self.contentView = hostingView

        self.hostingView.onIntrinsicSizeChanged = { [weak self] _ in
            guard let self = self, !self.isApplyingPosition else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self = self,
                      let anchor = self.lastAnchorRect,
                      let screen = self.lastScreenFrame else { return }
                self.applyPosition(near: anchor, on: screen)
            }
        }
    }

    public func reposition(near selectionGlobalRect: NSRect, on screenFrame: NSRect) {
        self.lastAnchorRect = selectionGlobalRect
        self.lastScreenFrame = screenFrame
        applyPosition(near: selectionGlobalRect, on: screenFrame)
        // Re-sync on the next runloop tick after SwiftUI finishes any pending `@Published` view rebuild!
        DispatchQueue.main.async { [weak self] in
            guard let self = self,
                  let anchor = self.lastAnchorRect,
                  let screen = self.lastScreenFrame else { return }
            self.applyPosition(near: anchor, on: screen)
        }
    }

    private func applyPosition(near selectionGlobalRect: NSRect, on screenFrame: NSRect) {
        guard !isApplyingPosition else { return }
        isApplyingPosition = true
        defer { isApplyingPosition = false }

        let gap: CGFloat = 2 // 8pt internal SwiftUI padding already provides comfortable visual margin!
        let twoRowReserve: CGFloat = 94 // Enough below-space for Row 1 + style sub-bar without jumping

        // Determine below vs above purely from selection & screen geometry (independent of transient fittingSize!)
        // so opening/closing sub-bars NEVER flips dock side or causes layout oscillation!
        let spaceBelow = selectionGlobalRect.minY - screenFrame.minY
        let spaceAbove = screenFrame.maxY - selectionGlobalRect.maxY
        let shouldDockBelow = (spaceBelow >= twoRowReserve + gap + 2) || (spaceBelow >= 56 && spaceBelow >= spaceAbove)
        let shouldDockAbove = !shouldDockBelow

        if viewModel.isDockedAboveSelection != shouldDockAbove {
            viewModel.isDockedAboveSelection = shouldDockAbove
        }

        hostingView.invalidateIntrinsicContentSize()
        hostingView.layoutSubtreeIfNeeded()
        let fitting = hostingView.fittingSize
        let cfg = AppPreferences.shared.config
        let hasRecordRow = (viewModel.isRecordingBarVisible && viewModel.allowsScreenRecording && cfg.enableVideoRecording)
        let hasLongShotRow = (viewModel.isLongShotBarVisible && viewModel.allowsScreenRecording && cfg.enableLongScreenshot)
        let rowCount = 1 + (viewModel.activeTool != nil ? 1 : 0) + (hasRecordRow ? 1 : 0) + (hasLongShotRow ? 1 : 0)
        let minExpectedHeight: CGFloat = (rowCount == 3) ? 136 : ((rowCount == 2) ? 94 : 52)
        let width = ceil(max(280, fitting.width))
        let height = ceil(max(minExpectedHeight, fitting.height))

        // Right-align visible dark pill (`width - 16`) with `selectionGlobalRect.maxX`
        let x = min(screenFrame.maxX - width, max(screenFrame.minX, selectionGlobalRect.maxX - width + 8))

        let y: CGFloat
        if shouldDockBelow {
            // Normal dock below selection: Row 1 is at the TOP of the window and hugs `selectionGlobalRect.minY`;
            // secondary sub-bars unfold DOWNWARD so Row 1 stays 100% motionless!
            let topY = selectionGlobalRect.minY - gap
            y = max(screenFrame.minY + 2, topY - height)
        } else if spaceAbove >= 56 {
            // Dock above selection: Row 1 is at the BOTTOM of the window and hugs `selectionGlobalRect.maxY`;
            // secondary sub-bars unfold UPWARD so we NEVER pre-reserve a 90pt empty gap above the selection!
            let visiblePillMinX = x + 8
            // Top-left size badge (`377 × 377 pt`) occupies `[sel.minX, sel.minX + ~112]` and `[sel.maxY + 8, sel.maxY + 32]`
            let overlapsTopLeftSizeBadge = viewModel.allowsScreenRecording && (visiblePillMinX < selectionGlobalRect.minX + 116)
            let bottomY = overlapsTopLeftSizeBadge
                ? (selectionGlobalRect.maxY + 28) // Pill bottom sits ~4pt cleanly above the `W × H pt` badge
                : selectionGlobalRect.maxY        // Pill bottom sits 8pt above selection border (flush with `W × H pt` badge!)
            y = max(screenFrame.minY + 2, min(bottomY, screenFrame.maxY - height - 2))
        } else {
            // Full-screen / ultra-tall selection touching both top and bottom edges: dock inside bottom-right,
            // with Row 1 at the bottom and secondary sub-bars unfolding UPWARD!
            y = max(screenFrame.minY + 4, selectionGlobalRect.minY + 4)
        }

        let target = NSRect(x: round(x), y: round(y), width: width, height: height)
        if frame != target {
            setFrame(target, display: true)
        }
    }
}
