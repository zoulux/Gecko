import AppKit
import Carbon
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

public struct PinBackupMetadata: Codable, Sendable {
    public let id: UUID
    public let groupIndex: Int
    public let frameX: Double
    public let frameY: Double
    public let baseWidth: Double
    public let baseHeight: Double
    public let zoomScale: Double
    public let opacity: Double
    public let quarterTurnsCW: Int
    public let flipHorizontal: Bool
    public let flipVertical: Bool
    public let isThumbnail: Bool
    public let sourceText: String?
    public let imageFileName: String
}

@MainActor
public final class PinPanel: NSPanel {
    public let pinID: UUID
    public var groupIndex: Int
    public private(set) var baseCGImage: CGImage
    public private(set) var baseLogicalSize: NSSize
    public private(set) var sourceText: String?
    public var lastSavedFileURL: URL?

    private static let filterCIContext = CIContext(options: [.useSoftwareRenderer: false])

    public var zoomScale: CGFloat = 1.0
    public var pinOpacity: CGFloat = 1.0
    /// 0, 1, 2, 3 clockwise 90-degree turns (`2` key = +1 CW, `1` key = -1 CCW)
    public var quarterTurnsCW: Int = 0 {
        didSet { if quarterTurnsCW != oldValue { cachedDisplayCGImage = nil } }
    }
    public var flipHorizontal: Bool = false {
        didSet { if flipHorizontal != oldValue { cachedDisplayCGImage = nil } }
    }
    public var flipVertical: Bool = false {
        didSet { if flipVertical != oldValue { cachedDisplayCGImage = nil } }
    }
    public var isGrayscale: Bool = false {
        didSet { if isGrayscale != oldValue { cachedDisplayCGImage = nil } }
    }
    public var isColorInverted: Bool = false {
        didSet { if isColorInverted != oldValue { cachedDisplayCGImage = nil } }
    }
    public var isQuickThumbnail: Bool = false
    /// Normalized sub-region (`0..1` in current unzoomed view) when right-drag region thumbnail (`选区缩略图`) is active.
    public var regionThumbnailNormalizedRect: CGRect?
    public var isClickThrough: Bool = false {
        didSet {
            ignoresMouseEvents = isClickThrough
            pinView?.needsDisplay = true
        }
    }

    public var onRequestClose: ((PinPanel, Bool) -> Void)? // (panel, permanentDestroy)
    public var onRequestOCR: ((CGImage, NSRect) -> Void)?
    public var onRequestMoveGroup: ((PinPanel, Int) -> Void)?
    public var onStateMutated: (() -> Void)?

    private let prefs: AppPreferences
    private var pinView: PinContentView?
    private let annotationHistory = AnnotationHistory()
    private let toolbarVM = SnipToolbarViewModel()
    private var attachedToolbar: SnipToolbarWindow?
    private var cachedDisplayCGImage: CGImage?
    private var flashTask: Task<Void, Never>?
    public private(set) var isAnnotatingOnPin: Bool = false
    public private(set) var isFlashing: Bool = false

    public init(
        pinID: UUID = UUID(),
        groupIndex: Int = 0,
        cgImage: CGImage,
        logicalSize: NSSize,
        initialOrigin: NSPoint,
        sourceText: String? = nil,
        prefs: AppPreferences = .shared
    ) {
        self.pinID = pinID
        self.groupIndex = groupIndex
        self.baseCGImage = cgImage
        self.baseLogicalSize = logicalSize
        self.sourceText = sourceText
        self.prefs = prefs
        self.pinOpacity = CGFloat(max(10, min(100, prefs.config.pinDefaultOpacityPercent))) / 100.0

        let initRect = NSRect(origin: initialOrigin, size: logicalSize)
        super.init(
            contentRect: initRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = prefs.config.pinWindowShadow
        self.hidesOnDeactivate = false
        self.level = .floating
        self.updateSpaceBehavior()
        self.isMovableByWindowBackground = false
        self.acceptsMouseMovedEvents = true
        self.isReleasedWhenClosed = false
        self.alphaValue = self.pinOpacity

        let view = PinContentView(panel: self, history: annotationHistory, toolbarVM: toolbarVM, prefs: prefs)
        self.pinView = view
        self.contentView = view

        setupAnnotationToolbar()
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown && event.modifierFlags.intersection([.command, .control]) != [] {
            pinView?.keyDown(with: event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    public func updateSpaceBehavior() {
        if prefs.config.pinToAllSpaces {
            collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        } else {
            collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        }
        hasShadow = prefs.config.pinWindowShadow
    }

    public var currentRotatedBaseSize: NSSize {
        if quarterTurnsCW % 2 == 1 {
            return NSSize(width: baseLogicalSize.height, height: baseLogicalSize.width)
        }
        return baseLogicalSize
    }

    public var targetWindowSize: NSSize {
        if isQuickThumbnail {
            return NSSize(
                width: CGFloat(max(24, prefs.config.pinThumbnailWidth)),
                height: CGFloat(max(24, prefs.config.pinThumbnailHeight))
            )
        }
        let base = currentRotatedBaseSize
        let subW = (regionThumbnailNormalizedRect?.width ?? 1.0) * base.width
        let subH = (regionThumbnailNormalizedRect?.height ?? 1.0) * base.height
        let maxDim = CGFloat(max(400, prefs.config.pinMaxWindowSize))
        return NSSize(
            width: max(20, min(maxDim, round(subW * zoomScale))),
            height: max(20, min(maxDim, round(subH * zoomScale)))
        )
    }

    public var isInThumbnailState: Bool {
        isQuickThumbnail || regionThumbnailNormalizedRect != nil
    }

    // MARK: - Transformations (Zoom, Opacity, Rotate, Flip, Thumbnail, Reset)

    public func applyZoom(multiplier: CGFloat, anchorInWindow: NSPoint?) {
        guard !isQuickThumbnail else { return }
        let oldFrame = frame
        let newScale = max(0.10, min(10.0, zoomScale * multiplier))
        let maxDim = CGFloat(max(400, prefs.config.pinMaxWindowSize))
        let rotBase = currentRotatedBaseSize
        if rotBase.width * newScale > maxDim || rotBase.height * newScale > maxDim {
            if multiplier > 1.0 { return }
        }
        zoomScale = newScale
        let newSize = targetWindowSize

        var newOrigin = oldFrame.origin
        if prefs.config.pinZoomAtCursor, let anchor = anchorInWindow, oldFrame.width > 0, oldFrame.height > 0 {
            let normX = anchor.x / oldFrame.width
            let normY = anchor.y / oldFrame.height
            let globalAnchor = NSPoint(x: oldFrame.minX + anchor.x, y: oldFrame.minY + anchor.y)
            newOrigin = NSPoint(
                x: round(globalAnchor.x - normX * newSize.width),
                y: round(globalAnchor.y - normY * newSize.height)
            )
        } else {
            newOrigin = NSPoint(
                x: round(oldFrame.midX - newSize.width * 0.5),
                y: round(oldFrame.midY - newSize.height * 0.5)
            )
        }

        setFrame(NSRect(origin: newOrigin, size: newSize), display: true)
        pinView?.showHUD(tr("缩放: \(Int(round(zoomScale * 100)))%", "Zoom: \(Int(round(zoomScale * 100)))%"))
        repositionAttachedToolbar()
        onStateMutated?()
    }

    public func adjustOpacity(delta: CGFloat) {
        pinOpacity = max(0.10, min(1.0, pinOpacity + delta))
        alphaValue = pinOpacity
        pinView?.showHUD(tr("透明度: \(Int(round(pinOpacity * 100)))%", "Opacity: \(Int(round(pinOpacity * 100)))%"))
        onStateMutated?()
    }

    public func rotate90(clockwise: Bool) {
        quarterTurnsCW = (quarterTurnsCW + (clockwise ? 1 : 3)) % 4
        let oldCenter = NSPoint(x: frame.midX, y: frame.midY)
        let newSize = targetWindowSize
        setFrame(
            NSRect(
                x: round(oldCenter.x - newSize.width * 0.5),
                y: round(oldCenter.y - newSize.height * 0.5),
                width: newSize.width,
                height: newSize.height
            ),
            display: true
        )
        pinView?.needsDisplay = true
        repositionAttachedToolbar()
        onStateMutated?()
    }

    public func toggleFlip(horizontal: Bool) {
        if horizontal {
            flipHorizontal.toggle()
        } else {
            flipVertical.toggle()
        }
        pinView?.needsDisplay = true
        onStateMutated?()
    }

    public func toggleQuickThumbnail() {
        let center = NSPoint(x: frame.midX, y: frame.midY)
        isQuickThumbnail.toggle()
        let newSize = targetWindowSize
        setFrame(
            NSRect(
                x: round(center.x - newSize.width * 0.5),
                y: round(center.y - newSize.height * 0.5),
                width: newSize.width,
                height: newSize.height
            ),
            display: true
        )
        if isQuickThumbnail {
            setPinAnnotationToolbarVisible(false)
        }
        pinView?.needsDisplay = true
        onStateMutated?()
    }

    public func applyRegionThumbnail(_ normalizedRect: CGRect) {
        let clamped = normalizedRect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard clamped.width >= 0.05, clamped.height >= 0.05 else { return }
        let globalSubOrigin = NSPoint(
            x: frame.minX + clamped.minX * frame.width,
            y: frame.minY + clamped.minY * frame.height
        )
        regionThumbnailNormalizedRect = clamped
        let newSize = targetWindowSize
        setFrame(NSRect(origin: globalSubOrigin, size: newSize), display: true)
        pinView?.showHUD(tr("选区缩略图", "Region thumbnail"))
        pinView?.needsDisplay = true
        onStateMutated?()
    }

    public func resetPin() {
        if isInThumbnailState && !prefs.config.thumbnailAcceptsReset {
            return
        }
        let center = NSPoint(x: frame.midX, y: frame.midY)
        isQuickThumbnail = false
        regionThumbnailNormalizedRect = nil
        zoomScale = 1.0
        quarterTurnsCW = 0
        flipHorizontal = false
        flipVertical = false
        pinOpacity = CGFloat(max(10, min(100, prefs.config.pinDefaultOpacityPercent))) / 100.0
        alphaValue = pinOpacity

        let newSize = targetWindowSize
        setFrame(
            NSRect(
                x: round(center.x - newSize.width * 0.5),
                y: round(center.y - newSize.height * 0.5),
                width: newSize.width,
                height: newSize.height
            ),
            display: true
        )
        pinView?.showHUD("100%")
        pinView?.needsDisplay = true
        repositionAttachedToolbar()
        onStateMutated?()
    }

    public func flashBorder() {
        flashTask?.cancel()
        isFlashing = true
        let origAlpha = pinOpacity
        if prefs.config.translucentOnFlash {
            alphaValue = max(0.35, origAlpha * 0.65)
        }
        pinView?.setFlashingBorder(true)
        flashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 260_000_000)
            guard !Task.isCancelled, let self = self else { return }
            self.pinView?.setFlashingBorder(false)
            self.alphaValue = self.pinOpacity
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }
            self.pinView?.setFlashingBorder(true)
            try? await Task.sleep(nanoseconds: 240_000_000)
            guard !Task.isCancelled else { return }
            self.pinView?.setFlashingBorder(false)
            self.alphaValue = self.pinOpacity
            self.isFlashing = false
        }
    }

    // MARK: - In-Pin Secondary Annotation Toolbar (`Space`)

    public func togglePinAnnotationToolbar() {
        guard !isQuickThumbnail else { return }
        setPinAnnotationToolbarVisible(!isAnnotatingOnPin)
    }

    public func setPinAnnotationToolbarVisible(_ visible: Bool) {
        isAnnotatingOnPin = visible
        if visible {
            if attachedToolbar == nil {
                attachedToolbar = SnipToolbarWindow(viewModel: toolbarVM)
            }
            repositionAttachedToolbar()
            attachedToolbar?.orderFrontRegardless()
        } else {
            toolbarVM.activeTool = nil
            releaseAttachedToolbar()
        }
        pinView?.needsDisplay = true
    }

    fileprivate func repositionAttachedToolbar() {
        guard isAnnotatingOnPin, let tb = attachedToolbar else { return }
        let sFrame = screen?.frame ?? NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        tb.reposition(near: frame, on: sFrame)
    }

    private func setupAnnotationToolbar() {
        toolbarVM.allowsScreenRecording = false
        annotationHistory.onChanged = { [weak self] in
            guard let self = self else { return }
            self.cachedDisplayCGImage = nil
            self.toolbarVM.canUndo = self.annotationHistory.canUndo
            self.toolbarVM.canRedo = self.annotationHistory.canRedo
            self.pinView?.needsDisplay = true
        }
        toolbarVM.onToolSelected = { [weak self] _ in
            self?.repositionAttachedToolbar()
            self?.pinView?.needsDisplay = true
        }
        toolbarVM.onStyleChanged = { [weak self] _ in
            self?.repositionAttachedToolbar()
            self?.pinView?.needsDisplay = true
        }
        toolbarVM.onUndo = { [weak self] in _ = self?.annotationHistory.undo() }
        toolbarVM.onRedo = { [weak self] in _ = self?.annotationHistory.redo() }
        toolbarVM.onOCR = { [weak self] in self?.triggerOCR() }
        toolbarVM.onPin = { [weak self] in self?.setPinAnnotationToolbarVisible(false) }
        toolbarVM.onSave = { [weak self] in self?.saveAsFile() }
        toolbarVM.onCancel = { [weak self] in self?.setPinAnnotationToolbarVisible(false) }
        toolbarVM.onConfirmCopy = { [weak self] in
            self?.copyImageToClipboard()
            self?.setPinAnnotationToolbarVisible(false)
        }
    }

    // MARK: - Export / Image Processing / Replace / Reveal in Finder

    public func replaceContent(cgImage: CGImage, logicalSize: NSSize, sourceText: String? = nil, fileURL: URL? = nil) {
        let oldCenter = NSPoint(x: frame.midX, y: frame.midY)
        self.baseCGImage = cgImage
        self.baseLogicalSize = logicalSize
        self.sourceText = sourceText
        self.lastSavedFileURL = fileURL
        self.cachedDisplayCGImage = nil
        self.annotationHistory.replaceAllWithoutUndo([])
        self.zoomScale = 1.0
        self.quarterTurnsCW = 0
        self.flipHorizontal = false
        self.flipVertical = false
        self.isQuickThumbnail = false
        self.regionThumbnailNormalizedRect = nil

        let newSize = targetWindowSize
        setFrame(
            NSRect(
                x: round(oldCenter.x - newSize.width * 0.5),
                y: round(oldCenter.y - newSize.height * 0.5),
                width: newSize.width,
                height: newSize.height
            ),
            display: true
        )
        pinView?.needsDisplay = true
        repositionAttachedToolbar()
        onStateMutated?()
    }

    public func pasteReplaceFromClipboard() {
        let pb = NSPasteboard.general
        if let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
           let first = images.first,
           let cg = first.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let sz = first.size.width > 1 ? first.size : NSSize(width: cg.width / 2, height: cg.height / 2)
            replaceContent(cgImage: cg, logicalSize: sz)
            pinView?.showHUD(tr("已粘贴替换", "Replaced from clipboard"))
            return
        }
        if prefs.config.enableTextToImagePin,
           let str = pb.string(forType: .string),
           let rendered = TextToImageRenderer.render(text: str, prefs: prefs) {
            replaceContent(cgImage: rendered.cgImage, logicalSize: rendered.logicalSize, sourceText: rendered.sourceText)
            pinView?.showHUD(tr("已粘贴替换", "Replaced from clipboard"))
        }
    }

    public func replaceWithImageFile() {
        let openPanel = NSOpenPanel()
        openPanel.allowedContentTypes = [.image]
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        guard openPanel.runModal() == .OK,
              let url = openPanel.url,
              let nsImg = NSImage(contentsOf: url),
              let cg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return
        }
        let scale = screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let sz = nsImg.size.width > 1 ? nsImg.size : NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale)
        replaceContent(cgImage: cg, logicalSize: sz, fileURL: url)
        pinView?.showHUD(tr("已替换为文件", "Replaced by file"))
    }

    public func revealInFinder() {
        if let existing = lastSavedFileURL, FileManager.default.fileExists(atPath: existing.path) {
            NSWorkspace.shared.activateFileViewerSelecting([existing])
            return
        }
        let backupDir = GeckoLogger.shared.baseDirectoryURL.appendingPathComponent("pin_backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let targetURL = backupDir.appendingPathComponent("\(pinID.uuidString).png")
        let cg = currentCompositedCGImage()
        if let png = OCRService.encodePNG(cg) {
            try? png.write(to: targetURL, options: .atomic)
            self.lastSavedFileURL = targetURL
            NSWorkspace.shared.activateFileViewerSelecting([targetURL])
        }
    }

    fileprivate func displayCGImage(with liveDraft: AnnotationItem?) -> CGImage {
        if let draft = liveDraft {
            var items = annotationHistory.items
            items.append(draft)
            return renderTransformedImage(annotations: items)
        }
        if let cached = cachedDisplayCGImage {
            return cached
        }
        if annotationHistory.items.isEmpty &&
           quarterTurnsCW == 0 &&
           !flipHorizontal &&
           !flipVertical &&
           !isGrayscale &&
           !isColorInverted {
            return baseCGImage
        }
        let rendered = renderTransformedImage(annotations: annotationHistory.items)
        cachedDisplayCGImage = rendered
        return rendered
    }

    public func currentCompositedCGImage() -> CGImage {
        displayCGImage(with: nil)
    }

    private func renderTransformedImage(annotations: [AnnotationItem]) -> CGImage {
        var base = ImageCompositor.renderComposite(
            baseCGImage: baseCGImage,
            logicalSize: baseLogicalSize,
            annotations: annotations
        )
        if isGrayscale || isColorInverted {
            base = Self.applyColorFilters(to: base, grayscale: isGrayscale, invert: isColorInverted)
        }
        if quarterTurnsCW == 0 && !flipHorizontal && !flipVertical {
            return base
        }
        let swapAxes = (quarterTurnsCW % 2 == 1)
        let outW = swapAxes ? base.height : base.width
        let outH = swapAxes ? base.width : base.height
        let space = base.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return base
        }
        ctx.translateBy(x: CGFloat(outW) * 0.5, y: CGFloat(outH) * 0.5)
        if flipHorizontal { ctx.scaleBy(x: -1, y: 1) }
        if flipVertical { ctx.scaleBy(x: 1, y: -1) }
        ctx.rotate(by: -CGFloat(quarterTurnsCW) * (.pi / 2.0))
        ctx.draw(base, in: CGRect(x: -CGFloat(base.width) * 0.5, y: -CGFloat(base.height) * 0.5, width: CGFloat(base.width), height: CGFloat(base.height)))
        return ctx.makeImage() ?? base
    }

    private static func applyColorFilters(to cgImage: CGImage, grayscale: Bool, invert: Bool) -> CGImage {
        var ci = CIImage(cgImage: cgImage)
        if grayscale, let mono = CIFilter(name: "CIPhotoEffectMono") {
            mono.setValue(ci, forKey: kCIInputImageKey)
            if let out = mono.outputImage { ci = out }
        }
        if invert, let inv = CIFilter(name: "CIColorInvert") {
            inv.setValue(ci, forKey: kCIInputImageKey)
            if let out = inv.outputImage { ci = out }
        }
        return filterCIContext.createCGImage(ci, from: ci.extent) ?? cgImage
    }

    public func copyImageToClipboard() {
        let cg = currentCompositedCGImage()
        let nsImg = NSImage(cgImage: cg, size: currentRotatedBaseSize)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([nsImg])
        pinView?.showHUD(tr("已复制图像", "Image copied"))
    }

    public func copyBackingTextOrOCR() {
        if let src = sourceText, !src.isEmpty {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(src, forType: .string)
            pinView?.showHUD(tr("已复制文本", "Text copied"))
        } else {
            guard prefs.config.enableOCR else { return }
            let cg = currentCompositedCGImage()
            pinView?.showHUD(tr("正在识别文本...", "Extracting text..."))
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if let res = try? await OCRService.recognize(cgImage: cg), !res.text.isEmpty {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(res.text, forType: .string)
                    self.pinView?.showHUD(tr("已复制识别文字", "OCR text copied"))
                } else {
                    self.pinView?.showHUD(tr("未识别到文本", "No text detected"))
                }
            }
        }
    }

    public func triggerOCR() {
        guard prefs.config.enableOCR else { return }
        let cg = currentCompositedCGImage()
        onRequestOCR?(cg, frame)
    }

    public func saveAsFile() {
        let cg = currentCompositedCGImage()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = OutputNaming.expandPattern(prefs.config.manualSavePattern)
        panel.allowedContentTypes = [.png, .jpeg, .tiff]
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension
            if let data = OutputNaming.encodeImage(cg, fileExtension: ext, quality: prefs.config.outputImageQuality) {
                try? data.write(to: url, options: .atomic)
                self.lastSavedFileURL = url
                pinView?.showHUD(tr("已保存", "Saved"))
            }
        }
    }

    public func quickSave() {
        let cg = currentCompositedCGImage()
        if let url = try? OutputNaming.saveImageToTemplatePath(
            cg,
            pathTemplate: prefs.config.quickSavePathPattern,
            quality: prefs.config.outputImageQuality
        ) {
            pinView?.showHUD(tr("已快捷保存", "Quick saved"))
            if prefs.config.quickSaveShowNotification {
                OutputNaming.postSaveNotificationIfNeeded(url: url)
            }
        }
    }

    public func printPin() {
        let cg = currentCompositedCGImage()
        let size = currentRotatedBaseSize
        let iv = NSImageView(frame: NSRect(origin: .zero, size: size))
        iv.image = NSImage(cgImage: cg, size: size)
        NSApp.activate(ignoringOtherApps: true)
        NSPrintOperation(view: iv).run()
    }

    public func hideAttachedWindows() {
        flashTask?.cancel()
        flashTask = nil
        isFlashing = false
        pinView?.cancelTransientTasks()
        releaseAttachedToolbar()
    }

    public func tearDownForPermanentClose() {
        hideAttachedWindows()
        cachedDisplayCGImage = nil
        contentView = nil
        pinView = nil
        orderOut(nil)
        close()
    }

    private func releaseAttachedToolbar() {
        attachedToolbar?.contentView = nil
        attachedToolbar?.orderOut(nil)
        attachedToolbar?.close()
        attachedToolbar = nil
    }
}

// MARK: - PinContentView

final class PinContentView: NSView, NSDraggingSource {
    private weak var panel: PinPanel?
    private let history: AnnotationHistory
    private let toolbarVM: SnipToolbarViewModel
    private let prefs: AppPreferences

    private var isHovered: Bool = false
    private var flashingBorder: Bool = false
    private var hudMessage: String?
    private var hudTask: Task<Void, Never>?
    private var trackingRef: NSTrackingArea?

    // Drag states
    private var windowDragStartGlobal: NSPoint?
    private var windowStartOrigin: NSPoint?
    private var optionFileDragAnchorLocal: NSPoint?
    private var didStartExternalFileDrag: Bool = false
    private var draftAnnotation: AnnotationItem?
    private var rightDragStartLocal: NSPoint?
    private var rightDragCurrentLocal: NSPoint?

    init(panel: PinPanel, history: AnnotationHistory, toolbarVM: SnipToolbarViewModel, prefs: AppPreferences) {
        self.panel = panel
        self.history = history
        self.toolbarVM = toolbarVM
        self.prefs = prefs
        super.init(frame: NSRect(origin: .zero, size: panel.baseLogicalSize))
        self.wantsLayer = true
        self.registerForDraggedTypes([.fileURL, .png, .tiff])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = trackingRef { removeTrackingArea(old) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingRef = area
    }

    func setFlashingBorder(_ flashing: Bool) {
        flashingBorder = flashing
        needsDisplay = true
    }

    func cancelTransientTasks() {
        hudTask?.cancel()
        hudTask = nil
        hudMessage = nil
        flashingBorder = false
    }

    func showHUD(_ text: String) {
        hudTask?.cancel()
        hudMessage = text
        needsDisplay = true
        hudTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 950_000_000)
            guard !Task.isCancelled, let self = self else { return }
            if self.hudMessage == text {
                self.hudMessage = nil
                self.needsDisplay = true
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext,
              let panel = panel else { return }

        let cg = panel.displayCGImage(with: draftAnnotation)
        ctx.saveGState()
        ctx.interpolationQuality = prefs.config.pinSmoothScaling ? .high : .none

        if let subNorm = panel.regionThumbnailNormalizedRect, !panel.isQuickThumbnail {
            // Crop sub-region of `cg` (note CGImage top-left Y vs AppKit bottom-left Y)
            let pxX = subNorm.minX * CGFloat(cg.width)
            let pxY = (1.0 - subNorm.maxY) * CGFloat(cg.height)
            let pxW = max(1, subNorm.width * CGFloat(cg.width))
            let pxH = max(1, subNorm.height * CGFloat(cg.height))
            if let subImg = cg.cropping(to: CGRect(x: pxX, y: pxY, width: pxW, height: pxH)) {
                ctx.draw(subImg, in: bounds)
            } else {
                ctx.draw(cg, in: bounds)
            }
        } else {
            ctx.draw(cg, in: bounds)
        }
        ctx.restoreGState()

        // Right-button drag region thumbnail selection preview
        if let rStart = rightDragStartLocal, let rCurr = rightDragCurrentLocal {
            let sel = CGRect(
                x: min(rStart.x, rCurr.x),
                y: min(rStart.y, rCurr.y),
                width: abs(rCurr.x - rStart.x),
                height: abs(rCurr.y - rStart.y)
            )
            ctx.saveGState()
            ctx.setStrokeColor(prefs.themeColor.cgColor)
            ctx.setLineWidth(2.0)
            ctx.setFillColor(prefs.themeColor.withAlphaComponent(0.16).cgColor)
            ctx.fill(sel)
            ctx.stroke(sel)
            ctx.restoreGState()
        }

        // Subtle Snipaste active/hover border
        let borderColor: NSColor
        let lineWidth: CGFloat
        if flashingBorder {
            borderColor = prefs.themeColor
            lineWidth = 3.0
        } else if panel.isKeyWindow || isHovered {
            borderColor = prefs.themeColor.withAlphaComponent(0.88)
            lineWidth = 1.5
        } else {
            borderColor = NSColor.black.withAlphaComponent(0.22)
            lineWidth = 1.0
        }
        ctx.setStrokeColor(borderColor.cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.stroke(bounds.insetBy(dx: lineWidth * 0.5, dy: lineWidth * 0.5))

        // Transient HUD pill (Zoom / Opacity / Copied) — pure CoreText, zero UIFoundation!
        if let msg = hudMessage {
            let ctFont = CoreTextRenderer.uiFont(prefs: prefs, scale: 0.86, weight: .semibold, monospacedDigits: true)
            let white = NSColor.white.cgColor
            if let (line, metrics) = CoreTextRenderer.makeLine(msg, font: ctFont, color: white) {
                let pillRect = CGRect(
                    x: 8,
                    y: max(6, bounds.height - metrics.height - 14),
                    width: metrics.width + 14,
                    height: metrics.height + 6
                )
                let path = CGPath(roundedRect: pillRect, cornerWidth: 5, cornerHeight: 5, transform: nil)
                ctx.setFillColor(NSColor.black.withAlphaComponent(0.76).cgColor)
                ctx.addPath(path)
                ctx.fillPath()
                CoreTextRenderer.drawPreparedLine(
                    line,
                    metrics: metrics,
                    atBottomLeft: CGPoint(x: pillRect.minX + 7, y: pillRect.minY + 3),
                    in: ctx
                )
            }
        }
    }

    // MARK: - Mouse & Modifier Priority Matching (`控制 -> 鼠标`)

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        guard let panel = panel else { return }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(self)

        if event.clickCount == 2 && toolbarVM.activeTool == nil {
            if handleConfiguredClickTrigger(.leftDoubleClick, flags: event.modifierFlags) {
                return
            }
        }

        // If an annotation tool is active on this pin, draw or erase on the pin!
        if let tool = toolbarVM.activeTool, !panel.isInThumbnailState, panel.quarterTurnsCW == 0 {
            let localInView = convert(event.locationInWindow, from: nil)
            let basePt = CGPoint(
                x: localInView.x / max(0.01, bounds.width) * panel.baseLogicalSize.width,
                y: localInView.y / max(0.01, bounds.height) * panel.baseLogicalSize.height
            )
            if tool == .counter {
                history.append(
                    AnnotationItem(
                        tool: .counter,
                        style: toolbarVM.style,
                        startPoint: basePt,
                        endPoint: basePt,
                        counterNumber: history.nextCounterNumber
                    )
                )
                return
            } else if tool != .text {
                draftAnnotation = AnnotationItem(
                    tool: tool,
                    style: toolbarVM.style,
                    startPoint: basePt,
                    endPoint: basePt,
                    points: [basePt]
                )
                return
            }
        }

        // Option + Left-Drag exports this Pin via native macOS Drag & Drop (respecting `keepOriginalOnDragDrop`!)
        if event.modifierFlags.contains(.option) && toolbarVM.activeTool == nil {
            optionFileDragAnchorLocal = convert(event.locationInWindow, from: nil)
            didStartExternalFileDrag = false
            windowDragStartGlobal = nil
            windowStartOrigin = nil
            return
        }
        optionFileDragAnchorLocal = nil
        didStartExternalFileDrag = false
        windowDragStartGlobal = NSEvent.mouseLocation
        windowStartOrigin = panel.frame.origin
    }

    override func mouseDragged(with event: NSEvent) {
        guard let panel = panel else { return }
        if let anchor = optionFileDragAnchorLocal, !didStartExternalFileDrag {
            let curr = convert(event.locationInWindow, from: nil)
            if hypot(curr.x - anchor.x, curr.y - anchor.y) >= 4 {
                didStartExternalFileDrag = true
                startExternalImageDragSession(with: event)
            }
            return
        }

        if var draft = draftAnnotation {
            let localInView = convert(event.locationInWindow, from: nil)
            let basePt = CGPoint(
                x: max(0, min(panel.baseLogicalSize.width, localInView.x / max(0.01, bounds.width) * panel.baseLogicalSize.width)),
                y: max(0, min(panel.baseLogicalSize.height, localInView.y / max(0.01, bounds.height) * panel.baseLogicalSize.height))
            )
            draft.endPoint = basePt
            if draft.tool == .pencil || draft.tool == .eraser || draft.tool == .marker || (draft.tool == .mosaic && draft.style.mosaicAreaMode == .brush) {
                draft.points.append(basePt)
            }
            draftAnnotation = draft
            needsDisplay = true
            return
        }

        guard let startGlobal = windowDragStartGlobal, let startOrigin = windowStartOrigin else { return }
        let now = NSEvent.mouseLocation
        let nextOrigin = NSPoint(
            x: startOrigin.x + (now.x - startGlobal.x),
            y: startOrigin.y + (now.y - startGlobal.y)
        )
        panel.setFrameOrigin(nextOrigin)
        panel.repositionAttachedToolbar()
    }

    override func mouseUp(with event: NSEvent) {
        if let draft = draftAnnotation {
            history.append(draft)
            draftAnnotation = nil
            needsDisplay = true
        }
        if windowDragStartGlobal != nil {
            panel?.onStateMutated?()
        }
        windowDragStartGlobal = nil
        windowStartOrigin = nil
        optionFileDragAnchorLocal = nil
        didStartExternalFileDrag = false
    }

    // MARK: - Native Drag & Drop (`贴图 -> 行为 -> 拖放操作时保留原贴图` / `keepOriginalOnDragDrop`)

    private func startExternalImageDragSession(with event: NSEvent) {
        guard let panel = panel else { return }
        let cg = panel.currentCompositedCGImage()
        guard let pngData = OCRService.encodePNG(cg) else { return }
        let fileName = OutputNaming.expandPattern(prefs.config.manualSavePattern)
        let cleanName = (fileName as NSString).pathExtension.isEmpty ? "\(fileName).png" : fileName
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(cleanName)
        try? pngData.write(to: tempURL, options: .atomic)

        let dragItem = NSDraggingItem(pasteboardWriter: tempURL as NSURL)
        let previewImage = NSImage(cgImage: cg, size: bounds.size)
        dragItem.setDraggingFrame(bounds, contents: previewImage)
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        guard let panel = panel else { return }
        if !operation.isEmpty && !prefs.config.keepOriginalOnDragDrop {
            panel.onRequestClose?(panel, false)
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let pb = sender.draggingPasteboard
        if pb.canReadObject(forClasses: [NSURL.self, NSImage.self], options: nil) {
            return .copy
        }
        return []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        var loadedImage: NSImage?
        var droppedFileURL: URL?

        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let firstURL = urls.first,
           let img = NSImage(contentsOf: firstURL) {
            loadedImage = img
            droppedFileURL = firstURL
        } else if let imgs = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
                  let firstImg = imgs.first {
            loadedImage = firstImg
        }

        guard let panel = panel,
              let nsImg = loadedImage,
              let cg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return false
        }
        let scale = panel.screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let sz = nsImg.size.width > 1 ? nsImg.size : NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale)

        if prefs.config.keepOriginalOnDragDrop {
            let newRect = NSRect(origin: NSPoint(x: panel.frame.minX + 24, y: panel.frame.minY - 24), size: sz)
            let newPin = PinManager.shared.pinImage(cg, at: newRect)
            newPin.lastSavedFileURL = droppedFileURL
        } else {
            panel.replaceContent(cgImage: cg, logicalSize: sz, fileURL: droppedFileURL)
            showHUD(tr("已拖入替换", "Replaced by drop"))
        }
        return true
    }

    override func otherMouseDown(with event: NSEvent) {
        _ = handleConfiguredClickTrigger(.middleClick, flags: event.modifierFlags)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let panel = panel else { return }
        panel.makeKeyAndOrderFront(nil)
        if handleConfiguredClickTrigger(.rightClick, flags: event.modifierFlags) {
            return
        }
        rightDragStartLocal = convert(event.locationInWindow, from: nil)
        rightDragCurrentLocal = nil
    }

    override func rightMouseDragged(with event: NSEvent) {
        guard let panel = panel, rightDragStartLocal != nil else { return }
        let cfg = prefs.config
        guard cfg.mouseRegionThumbnailPin.matches(trigger: .rightDrag, flags: event.modifierFlags),
              !panel.isQuickThumbnail else { return }
        let curr = convert(event.locationInWindow, from: nil)
        if let start = rightDragStartLocal, hypot(curr.x - start.x, curr.y - start.y) >= 5 {
            rightDragCurrentLocal = curr
            needsDisplay = true
        }
    }

    override func rightMouseUp(with event: NSEvent) {
        defer {
            rightDragStartLocal = nil
            rightDragCurrentLocal = nil
            needsDisplay = true
        }
        if let panel = panel, let start = rightDragStartLocal, let end = rightDragCurrentLocal, bounds.width > 1, bounds.height > 1 {
            let subRect = CGRect(
                x: max(0, min(start.x, end.x)) / bounds.width,
                y: max(0, min(start.y, end.y)) / bounds.height,
                width: abs(end.x - start.x) / bounds.width,
                height: abs(end.y - start.y) / bounds.height
            )
            if subRect.width >= 0.06 && subRect.height >= 0.06 {
                panel.applyRegionThumbnail(subRect)
                return
            }
        }
        presentContextMenu(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let panel = panel else { return }
        let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.deltaY
        guard abs(delta) > 0.01 else { return }

        if toolbarVM.activeTool != nil {
            toolbarVM.adjustSizeByScroll(delta: delta)
            return
        }

        let cfg = prefs.config
        let flags = event.modifierFlags

        // Top-to-bottom priority matching per `控制 -> 鼠标` ("* 如有冲突，由上至下优先匹配")
        if cfg.mouseZoomPin.matchesScroll(flags: flags) {
            let factor: CGFloat = delta > 0 ? 1.06 : (1.0 / 1.06)
            let localPt = convert(event.locationInWindow, from: nil)
            panel.applyZoom(multiplier: factor, anchorInWindow: localPt)
            return
        }
        if cfg.mouseOpacityPin.matchesScroll(flags: flags) || flags.contains(.control) {
            let step: CGFloat = delta > 0 ? 0.05 : -0.05
            panel.adjustOpacity(delta: step)
            return
        }
    }

    override func magnify(with event: NSEvent) {
        guard let panel = panel else { return }
        let factor = max(0.5, min(2.0, 1.0 + event.magnification))
        let localPt = convert(event.locationInWindow, from: nil)
        panel.applyZoom(multiplier: factor, anchorInWindow: localPt)
    }

    /// Evaluates `控制 -> 鼠标` click bindings in top-to-bottom priority order!
    private func handleConfiguredClickTrigger(_ trigger: PinMouseTrigger, flags: NSEvent.ModifierFlags) -> Bool {
        guard let panel = panel else { return false }
        let cfg = prefs.config
        if cfg.mouseClosePin.matches(trigger: trigger, flags: flags) {
            panel.onRequestClose?(panel, false)
            return true
        }
        if cfg.mouseResetPin.matches(trigger: trigger, flags: flags) {
            panel.resetPin()
            return true
        }
        if cfg.mouseQuickThumbnailPin.matches(trigger: trigger, flags: flags) {
            panel.toggleQuickThumbnail()
            return true
        }
        if cfg.mouseCopyTextPin.matches(trigger: trigger, flags: flags) {
            panel.copyBackingTextOrOCR()
            return true
        }
        return false
    }

    // MARK: - Keyboard Controls on Focused Pin

    override func keyDown(with event: NSEvent) {
        guard let panel = panel else { return }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let hasCmdOrCtrl = flags.contains(.command) || flags.contains(.control)
        let keyCode = Int(event.keyCode)

        // Custom In-App Annotation Tool Shortcuts (`首选项 -> 控制 -> 应用内快捷键`)
        if let matchedTool = prefs.matchedAnnotationTool(for: event) {
            if !panel.isAnnotatingOnPin {
                panel.setPinAnnotationToolbarVisible(true)
            }
            toolbarVM.activateOrToggleTool(matchedTool)
            return
        }

        // When annotating on a Pin with an active drawing tool, support Snipaste's `Tab` and `1/2` / `[/]` pen width shortcuts!
        if panel.isAnnotatingOnPin, toolbarVM.activeTool != nil, !hasCmdOrCtrl {
            if keyCode == kVK_Tab {
                _ = toolbarVM.togglePairedSubTool()
                return
            }
            if keyCode == kVK_ANSI_1 || keyCode == kVK_ANSI_LeftBracket {
                toolbarVM.adjustSizeByScroll(delta: -1)
                return
            }
            if keyCode == kVK_ANSI_2 || keyCode == kVK_ANSI_RightBracket {
                toolbarVM.adjustSizeByScroll(delta: 1)
                return
            }
        }

        switch keyCode {
        case kVK_Escape:
            if panel.isAnnotatingOnPin && toolbarVM.activeTool != nil {
                toolbarVM.clearActiveDrawingTool()
                return
            }
            panel.onRequestClose?(panel, flags.contains(.shift))
            return
        case kVK_Space:
            panel.togglePinAnnotationToolbar()
            return
        case kVK_ANSI_1:
            // Snipaste Paste-only `1`: Rotate clockwise by 90 degrees!
            if !hasCmdOrCtrl { panel.rotate90(clockwise: true); return }
        case kVK_ANSI_2:
            // Snipaste Paste-only `2`: Rotate counter-clockwise by 90 degrees!
            if !hasCmdOrCtrl { panel.rotate90(clockwise: false); return }
        case kVK_ANSI_3:
            if !hasCmdOrCtrl { panel.toggleFlip(horizontal: true); return }
        case kVK_ANSI_4:
            if !hasCmdOrCtrl { panel.toggleFlip(horizontal: false); return }
        case kVK_ANSI_5:
            // Snipaste Paste-only `5`: Toggle grayscale conversion!
            if !hasCmdOrCtrl { panel.isGrayscale.toggle(); needsDisplay = true; return }
        case kVK_ANSI_6:
            // Snipaste Paste-only `6`: Toggle color inversion!
            if !hasCmdOrCtrl { panel.isColorInverted.toggle(); needsDisplay = true; return }
        case kVK_ANSI_Equal, kVK_ANSI_KeypadPlus:
            if flags.contains(.command) && prefs.config.mouseOpacityPin.keyStep == .plusMinus {
                panel.adjustOpacity(delta: 0.1)
            } else if prefs.config.mouseZoomPin.keyStep == .plusMinus {
                panel.applyZoom(multiplier: 1.15, anchorInWindow: nil)
            }
            return
        case kVK_ANSI_Minus, kVK_ANSI_KeypadMinus:
            if flags.contains(.command) && prefs.config.mouseOpacityPin.keyStep == .plusMinus {
                panel.adjustOpacity(delta: -0.1)
            } else if prefs.config.mouseZoomPin.keyStep == .plusMinus {
                panel.applyZoom(multiplier: 1.0 / 1.15, anchorInWindow: nil)
            }
            return
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
            let step: CGFloat = flags.contains(.shift) ? 10.0 : 1.0
            let dx: CGFloat = (keyCode == kVK_LeftArrow) ? -step : ((keyCode == kVK_RightArrow) ? step : 0)
            let dy: CGFloat = (keyCode == kVK_DownArrow) ? -step : ((keyCode == kVK_UpArrow) ? step : 0)
            panel.setFrameOrigin(NSPoint(x: panel.frame.origin.x + dx, y: panel.frame.origin.y + dy))
            panel.repositionAttachedToolbar()
            panel.onStateMutated?()
            return
        default:
            break
        }

        if prefs.config.inAppPrintHotkey.matches(event: event) {
            panel.printPin()
            return
        }

        if hasCmdOrCtrl {
            switch keyCode {
            case kVK_ANSI_C:
                panel.copyImageToClipboard()
            case kVK_ANSI_S:
                if flags.contains(.shift) {
                    panel.quickSave()
                } else {
                    panel.saveAsFile()
                }
            case kVK_ANSI_O:
                if prefs.config.enableOCR {
                    panel.triggerOCR()
                }
            case kVK_ANSI_W:
                panel.onRequestClose?(panel, false)
            case kVK_ANSI_Z:
                if flags.contains(.shift) {
                    _ = history.redo()
                } else {
                    _ = history.undo()
                }
            default:
                break
            }
        }
    }

    // MARK: - 1:1 Snipaste Pin Right-Click Context Menu

    private func presentContextMenu(with event: NSEvent) {
        guard let panel = panel else { return }
        let menu = NSMenu(title: tr("贴图菜单", "Pin Menu"))

        // Group 1: 复制图像 / 图像另存为...
        menu.addItem(makeItem(tr("复制图像", "Copy image"), action: #selector(ctxCopyImage)))
        menu.addItem(makeItem(tr("图像另存为...", "Save image as..."), action: #selector(ctxSaveAs)))
        menu.addItem(.separator())

        // Group 2: 显示工具条 / 窗口阴影
        let toolbarItem = makeItem(tr("显示工具条", "Show toolbar"), action: #selector(ctxToggleAnnotate))
        toolbarItem.state = panel.isAnnotatingOnPin ? .on : .off
        menu.addItem(toolbarItem)

        let shadowItem = makeItem(tr("窗口阴影", "Window shadow"), action: #selector(ctxToggleShadow))
        shadowItem.state = panel.hasShadow ? .on : .off
        menu.addItem(shadowItem)
        menu.addItem(.separator())

        // Group 3: 缩放 ▶ / 图像处理 ▶
        let zoomMenu = NSMenu()
        for pct in [25, 33, 50, 100, 125, 150, 200, 300] {
            let title = (pct == 33) ? "33.3%" : "\(pct)%"
            let item = NSMenuItem(title: title, action: #selector(ctxSetZoom(_:)), keyEquivalent: "")
            item.target = self
            item.tag = pct
            if Int(round(panel.zoomScale * 100)) == pct { item.state = .on }
            zoomMenu.addItem(item)
        }
        zoomMenu.addItem(.separator())
        let thumbItem = makeItem(tr("快速缩略图", "Thumbnail mode"), action: #selector(ctxToggleThumb))
        thumbItem.state = panel.isQuickThumbnail ? .on : .off
        zoomMenu.addItem(thumbItem)

        let smoothItem = makeItem(tr("平滑缩放", "Smooth scaling"), action: #selector(ctxToggleSmoothScaling))
        smoothItem.state = prefs.config.pinSmoothScaling ? .on : .off
        zoomMenu.addItem(smoothItem)

        let zoomRoot = NSMenuItem(title: tr("缩放", "Zoom"), action: nil, keyEquivalent: "")
        zoomRoot.submenu = zoomMenu
        menu.addItem(zoomRoot)

        let procMenu = NSMenu()
        procMenu.addItem(makeItem(tr("顺时针旋转 90° (1)", "Rotate 90° CW (1)"), action: #selector(ctxRotateCW)))
        procMenu.addItem(makeItem(tr("逆时针旋转 90° (2)", "Rotate 90° CCW (2)"), action: #selector(ctxRotateCCW)))
        procMenu.addItem(makeItem(tr("水平翻转 (3)", "Flip horizontally (3)"), action: #selector(ctxFlipH)))
        procMenu.addItem(makeItem(tr("垂直翻转 (4)", "Flip vertically (4)"), action: #selector(ctxFlipV)))
        procMenu.addItem(.separator())

        let grayItem = makeItem(tr("灰度图 (5)", "Grayscale (5)"), action: #selector(ctxToggleGrayscale))
        grayItem.state = panel.isGrayscale ? .on : .off
        procMenu.addItem(grayItem)

        let invItem = makeItem(tr("反色 (6)", "Invert color (6)"), action: #selector(ctxToggleInvert))
        invItem.state = panel.isColorInverted ? .on : .off
        procMenu.addItem(invItem)

        procMenu.addItem(.separator())
        let opMenu = NSMenu()
        for pct in [100, 80, 60, 40, 20] {
            let item = NSMenuItem(title: "\(pct)%", action: #selector(ctxSetOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.tag = pct
            if abs(Int(round(panel.pinOpacity * 100)) - pct) <= 4 { item.state = .on }
            opMenu.addItem(item)
        }
        let opPct = Int(round(panel.pinOpacity * 100))
        let opRoot = NSMenuItem(title: tr("不透明度 (\(opPct)%)", "Opacity (\(opPct)%)"), action: nil, keyEquivalent: "")
        opRoot.submenu = opMenu
        procMenu.addItem(opRoot)

        let ctItem = makeItem(tr("鼠标穿透", "Mouse click-through"), action: #selector(ctxClickThrough))
        ctItem.state = panel.isClickThrough ? .on : .off
        procMenu.addItem(ctItem)

        let procRoot = NSMenuItem(title: tr("图像处理", "Image processing"), action: nil, keyEquivalent: "")
        procRoot.submenu = procMenu
        menu.addItem(procRoot)
        menu.addItem(.separator())

        // Group 4: 粘贴 / 替换为文件... / 移动到分组 ▶ / 在文件夹中查看
        menu.addItem(makeItem(tr("粘贴", "Paste"), action: #selector(ctxPasteReplace)))
        menu.addItem(makeItem(tr("替换为文件...", "Replace by file..."), action: #selector(ctxReplaceWithFile)))

        let grpMenu = NSMenu()
        for g in 0..<5 {
            let item = NSMenuItem(title: tr("贴图组 \(g + 1)", "Group \(g + 1)"), action: #selector(ctxMoveGroup(_:)), keyEquivalent: "")
            item.target = self
            item.tag = g
            if panel.groupIndex == g { item.state = .on }
            grpMenu.addItem(item)
        }
        let grpRoot = NSMenuItem(title: tr("移动到分组", "Move to group"), action: nil, keyEquivalent: "")
        grpRoot.submenu = grpMenu
        menu.addItem(grpRoot)

        menu.addItem(makeItem(tr("在文件夹中查看", "Show in Finder"), action: #selector(ctxRevealInFinder)))
        menu.addItem(.separator())

        // Group 5: 关闭 / 销毁
        menu.addItem(makeItem(tr("关闭", "Close"), action: #selector(ctxClose)))
        menu.addItem(makeItem(tr("销毁", "Destroy"), action: #selector(ctxDestroy)))
        menu.addItem(.separator())

        // Group 6: W × H ▶ (Info & Quick Utilities Submenu)
        let dispW = Int(round(panel.frame.width))
        let dispH = Int(round(panel.frame.height))
        let infoMenu = NSMenu()
        let rawInfo = NSMenuItem(
            title: tr(
                "原始像素: \(panel.baseCGImage.width) × \(panel.baseCGImage.height) px",
                "Raw pixels: \(panel.baseCGImage.width) × \(panel.baseCGImage.height) px"
            ),
            action: nil,
            keyEquivalent: ""
        )
        rawInfo.isEnabled = false
        infoMenu.addItem(rawInfo)
        infoMenu.addItem(makeItem(tr("复制尺寸 (\(dispW) × \(dispH))", "Copy dimensions (\(dispW) × \(dispH))"), action: #selector(ctxCopyDimensions)))
        if prefs.config.enableOCR {
            infoMenu.addItem(makeItem(tr("文字识别 (OCR)", "Extract text (OCR)"), action: #selector(ctxOCR)))
        }
        infoMenu.addItem(makeItem(tr("快捷保存", "Quick save"), action: #selector(ctxQuickSave)))
        infoMenu.addItem(makeItem(tr("打印...", "Print..."), action: #selector(ctxPrint)))
        infoMenu.addItem(.separator())
        infoMenu.addItem(makeItem(tr("重置贴图", "Reset"), action: #selector(ctxReset)))

        let dimRoot = NSMenuItem(title: "\(dispW) × \(dispH)", action: nil, keyEquivalent: "")
        dimRoot.submenu = infoMenu
        menu.addItem(dimRoot)

        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    private func makeItem(_ title: String, key: String = "", action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func ctxCopyImage() { panel?.copyImageToClipboard() }
    @objc private func ctxOCR() { panel?.triggerOCR() }
    @objc private func ctxSaveAs() { panel?.saveAsFile() }
    @objc private func ctxQuickSave() { panel?.quickSave() }
    @objc private func ctxPrint() { panel?.printPin() }
    @objc private func ctxToggleAnnotate() { panel?.togglePinAnnotationToolbar() }
    @objc private func ctxToggleShadow() {
        guard let panel = panel else { return }
        panel.hasShadow.toggle()
        panel.invalidateShadow()
    }
    @objc private func ctxSetZoom(_ sender: NSMenuItem) {
        guard let panel = panel else { return }
        let target: CGFloat = (sender.tag == 33) ? (1.0 / 3.0) : (CGFloat(sender.tag) / 100.0)
        panel.applyZoom(multiplier: target / max(0.05, panel.zoomScale), anchorInWindow: nil)
    }
    @objc private func ctxToggleSmoothScaling() {
        prefs.config.pinSmoothScaling.toggle()
        needsDisplay = true
    }
    @objc private func ctxToggleGrayscale() {
        panel?.isGrayscale.toggle()
        needsDisplay = true
    }
    @objc private func ctxToggleInvert() {
        panel?.isColorInverted.toggle()
        needsDisplay = true
    }
    @objc private func ctxSetOpacity(_ sender: NSMenuItem) {
        guard let panel = panel else { return }
        let target = CGFloat(sender.tag) / 100.0
        panel.adjustOpacity(delta: target - panel.pinOpacity)
    }
    @objc private func ctxRotateCCW() { panel?.rotate90(clockwise: false) }
    @objc private func ctxRotateCW() { panel?.rotate90(clockwise: true) }
    @objc private func ctxFlipH() { panel?.toggleFlip(horizontal: true) }
    @objc private func ctxFlipV() { panel?.toggleFlip(horizontal: false) }
    @objc private func ctxPasteReplace() { panel?.pasteReplaceFromClipboard() }
    @objc private func ctxReplaceWithFile() { panel?.replaceWithImageFile() }
    @objc private func ctxMoveGroup(_ sender: NSMenuItem) {
        guard let panel = panel else { return }
        panel.onRequestMoveGroup?(panel, sender.tag)
    }
    @objc private func ctxRevealInFinder() { panel?.revealInFinder() }
    @objc private func ctxToggleThumb() { panel?.toggleQuickThumbnail() }
    @objc private func ctxReset() { panel?.resetPin() }
    @objc private func ctxClickThrough() { panel?.isClickThrough.toggle() }
    @objc private func ctxCopyDimensions() {
        guard let panel = panel else { return }
        let txt = "\(Int(round(panel.frame.width))) × \(Int(round(panel.frame.height)))"
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(txt, forType: .string)
        showHUD(tr("已复制尺寸", "Dimensions copied"))
    }
    @objc private func ctxClose() {
        guard let panel = panel else { return }
        panel.onRequestClose?(panel, false)
    }
    @objc private func ctxDestroy() {
        guard let panel = panel else { return }
        panel.onRequestClose?(panel, true)
    }
}
