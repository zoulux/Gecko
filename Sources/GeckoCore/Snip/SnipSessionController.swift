import AppKit
import Carbon
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum SnipLaunchMode {
    case normal
    case autoCopyOnSelect
    case customLastRegion
}

@MainActor
public final class SnipSessionController: SnipCanvasDelegate {
    public static let shared = SnipSessionController()

    public var onPinRequested: ((CGImage, NSRect) -> Void)?
    /// `(cgImage, selectionGlobalRect, duringActiveSnip)`
    public var onOCRRequested: ((CGImage, NSRect, Bool) -> Void)?

    public private(set) var isSnipping: Bool = false
    public private(set) var sessionPhase: SnipInteractionPhase = .detecting
    public private(set) var selectionGlobalRect: NSRect?
    public private(set) var detectedRegion: DetectedRegion?
    public private(set) var cursorGlobalPoint: NSPoint = NSEvent.mouseLocation
    public private(set) var selectedAnnotationID: UUID?
    public private(set) var draftAnnotation: AnnotationItem?

    private var launchMode: SnipLaunchMode = .normal
    private var overlays: [SnipOverlayWindow] = []
    private var canvasViews: [SnipCanvasView] = []
    private var windowDetector: WindowDetector?
    private var hierarchyCache: [DetectedRegion] = []
    private var hierarchyDepthIndex: Int = 0

    private let history = AnnotationHistory()
    private let toolbarVM = SnipToolbarViewModel()
    private var toolbarWindow: SnipToolbarWindow?

    // Drag states
    private enum DragOperation {
        case none
        case creatingSelection(anchorGlobal: NSPoint)
        case movingSelection(initialRect: NSRect, startGlobal: NSPoint)
        case resizingSelection(handle: SnipResizeHandle, initialRect: NSRect)
        case drawingAnnotation
        case movingAnnotation(id: UUID, lastLocalPoint: CGPoint)
    }
    private var dragOp: DragOperation = .none
    private var previousShiftDown: Bool = false
    private var historyReplayIndex: Int = -1
    private var isToolbarHiddenBySpace: Bool = false
    private var transientDetectUIElementsOverride: Bool? = nil
    private var activeCapturedDisplayID: CGDirectDisplayID?
    private var captureGeneration: UInt64 = 0
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var isCursorHiddenBySnip: Bool = false
    private var isEndingSnip: Bool = false
    private var isSyntheticTestSession: Bool = false
    private var activeSystemSnipProcess: Process?

    private let prefs = AppPreferences.shared

    private init() {
        setupToolbarCallbacks()
        setupEmbeddedRecordingWiring()
        setupEmbeddedLongShotWiring()
        history.onChanged = { [weak self] in
            guard let self = self else { return }
            self.toolbarVM.canUndo = self.history.canUndo
            self.toolbarVM.canRedo = self.history.canRedo
            self.refreshAllCanvases()
        }
    }

    public var activeTool: AnnotationToolType? { toolbarVM.activeTool }
    public var currentStyle: AnnotationStyle { toolbarVM.style }
    public var annotations: [AnnotationItem] { history.items }
    public var isEditingText: Bool { canvasViews.contains(where: \.hasActiveTextEditor) }
    public var isVideoModeActive: Bool { toolbarVM.isRecordingBarVisible }
    public var videoRecordingState: RecordingLifecycleState { RecordingSessionController.shared.hudVM.state }
    public var isLongShotActive: Bool { toolbarVM.isLongShotBarVisible }

    // MARK: - Start / End Session

    public func startSnip(mode: SnipLaunchMode = .normal) {
        if RecordingSessionController.shared.isSessionOpen {
            RecordingSessionController.shared.cancelSession()
        }
        if LongScreenshotController.shared.isSessionActive {
            LongScreenshotController.shared.stopSession()
        }
        guard !isSnipping else { return }

        // Strict permission separation:
        // If user has NOT granted macOS Screen Recording permission (e.g. they only want screenshots without opening
        // video/screen recording permissions), seamlessly use Apple's built-in interactive `/usr/sbin/screencapture -i`
        // (0 permissions required!), then open the captured region directly in Gecko's annotation/Pin/OCR canvas!
        let shouldHidePins = prefs.config.hidePinsDuringSnip
        if shouldHidePins {
            PinManager.shared.setTemporarilyHiddenForSnip(true)
        }
        let visiblePinWindowIDs: Set<CGWindowID> = shouldHidePins
            ? []
            : PinManager.shared.visibleCurrentGroupPinWindowIDs

        if !PermissionsManager.hasScreenRecordingPermission {
            GeckoLogger.shared.log("未开启录屏权限，使用系统免权限交互截图通道 (/usr/sbin/screencapture -i)", level: .normal, category: "Snip")
            startZeroPermissionSystemSnip(mode: mode)
            return
        }

        let initialFocusPoint: NSPoint = {
            if mode == .customLastRegion, let lastRect = SnipHistoryStore.shared.latestRegion {
                return NSPoint(x: lastRect.midX, y: lastRect.midY)
            }
            return NSEvent.mouseLocation
        }()
        guard let targetScreen = ScreenSnapshotService.screenContaining(globalPoint: initialFocusPoint) else {
            PinManager.shared.setTemporarilyHiddenForSnip(false)
            return
        }

        // Capture z-ordered window geometry BEFORE opening Gecko's own overlay window!
        let startTs = DispatchTime.now()
        let detector = WindowDetector(
            includedOwnWindowIDs: visiblePinWindowIDs,
            warmUpAccessibility: prefs.config.autoDetectUIElements
        )
        GeckoLogger.shared.log(
            "窗口探测器就绪: 候选窗口=\(detector.windowCount), 保留贴图=\(visiblePinWindowIDs.count), 辅助功能=\(PermissionsManager.hasAccessibilityPermission), 元素识别=\(prefs.config.autoDetectUIElements)",
            level: .normal,
            category: "Snip"
        )
        self.launchMode = mode
        self.isSnipping = true
        self.activeCapturedDisplayID = ScreenSnapshotService.displayID(for: targetScreen)
        self.captureGeneration &+= 1
        let gen = self.captureGeneration
        self.installCrossScreenMouseMonitors()

        Task { @MainActor in
            do {
                let snapshot = try await ScreenSnapshotService.captureDisplay(
                    for: targetScreen,
                    excludingProcessID: ProcessInfo.processInfo.processIdentifier,
                    includedOwnWindowIDs: visiblePinWindowIDs,
                    prefs: self.prefs
                )
                guard self.isSnipping, self.captureGeneration == gen else { return }
                self.activeCapturedDisplayID = snapshot.displayID
                let elapsedMs = (DispatchTime.now().uptimeNanoseconds - startTs.uptimeNanoseconds) / 1_000_000
                GeckoLogger.shared.log("当前光标屏幕定格采集完成: displayID=\(snapshot.displayID), 耗时 \(elapsedMs)ms", level: .verbose, category: "Snip")
                self.presentOverlays(with: [snapshot], detector: detector, mode: mode)
            } catch {
                guard self.captureGeneration == gen else { return }
                self.removeCrossScreenMouseMonitors()
                self.isSnipping = false
                // Fallback gracefully to zero-permission system snip if capture fails!
                self.startZeroPermissionSystemSnip(mode: mode)
            }
        }
    }

    /// Zero-permission interactive screenshot powered by Apple's built-in `/usr/sbin/screencapture -i`.
    /// Requires NO Screen Recording, Microphone, or Accessibility permissions, while still supporting
    /// Gecko's full annotation tools, path eraser, OCR, F3 pinning, and saving!
    private func startZeroPermissionSystemSnip(mode: SnipLaunchMode) {
        guard !isSnipping else { return }
        isSnipping = true
        captureGeneration &+= 1
        let gen = captureGeneration
        let tempPNG = FileManager.default.temporaryDirectory
            .appendingPathComponent("gecko_sys_snip_\(UUID().uuidString).png")

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = ["-i", "-x", tempPNG.path]
        self.activeSystemSnipProcess = proc

        Task.detached(priority: .userInitiated) {
            try? proc.run()
            proc.waitUntilExit()

            let captured: CGImage? = {
                guard proc.terminationStatus == 0,
                      FileManager.default.fileExists(atPath: tempPNG.path),
                      let src = CGImageSourceCreateWithURL(tempPNG as CFURL, nil) else {
                    return nil
                }
                return CGImageSourceCreateImageAtIndex(src, 0, nil)
            }()
            try? FileManager.default.removeItem(at: tempPNG)

            await MainActor.run {
                if self.activeSystemSnipProcess === proc {
                    self.activeSystemSnipProcess = nil
                }
                guard self.captureGeneration == gen else { return }
                self.isSnipping = false
                guard let cgImg = captured else {
                    PinManager.shared.setTemporarilyHiddenForSnip(false)
                    return
                }
                self.handleZeroPermissionCapturedImage(cgImg, mode: mode)
            }
        }
    }

    private func handleZeroPermissionCapturedImage(_ cgImage: CGImage, mode: SnipLaunchMode) {
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let scale = targetScreen?.backingScaleFactor ?? 2.0
        let screenFrame = targetScreen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let logicalSize = NSSize(
            width: max(16, round(CGFloat(cgImage.width) / scale)),
            height: max(16, round(CGFloat(cgImage.height) / scale))
        )

        if mode == .autoCopyOnSelect {
            PinManager.shared.setTemporarilyHiddenForSnip(false)
            triggerAutoSaveIfEnabled(cgImage)
            let nsImg = NSImage(cgImage: cgImage, size: logicalSize)
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([nsImg])
            if prefs.config.playSoundOnCopy {
                SoundPlayer.play(path: prefs.config.soundFilePath)
            }
            return
        }

        // Compose a synthetic screen canvas centered around the captured image so the user gets
        // Gecko's full Snipaste annotation toolbar, path eraser, OCR side-card, and F3 Pin with 0 permissions!
        let screenPxW = max(cgImage.width, Int(round(screenFrame.width * scale)))
        let screenPxH = max(cgImage.height, Int(round(screenFrame.height * scale)))
        let selOrigin = NSPoint(
            x: round(screenFrame.midX - logicalSize.width * 0.5),
            y: round(screenFrame.midY - logicalSize.height * 0.5)
        )
        let selRect = NSRect(origin: selOrigin, size: logicalSize)

        let space = cgImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: screenPxW,
            height: screenPxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return }

        ctx.setFillColor(NSColor(srgbRed: 0.08, green: 0.09, blue: 0.11, alpha: 1.0).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: screenPxW, height: screenPxH))
        let drawX = round((selRect.minX - screenFrame.minX) * scale)
        let drawY = round((selRect.minY - screenFrame.minY) * scale)
        ctx.draw(cgImage, in: CGRect(x: drawX, y: drawY, width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)))
        guard let fullCanvasCG = ctx.makeImage() else { return }

        let displayID = (targetScreen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
        let syntheticSnap = DisplaySnapshot(
            displayID: displayID,
            screenFrame: screenFrame,
            scaleFactor: scale,
            cgImage: fullCanvasCG,
            colorSpaceOption: prefs.config.magnifierColorSpace
        )

        self.isSnipping = true
        self.launchMode = .normal
        self.presentOverlays(with: [syntheticSnap], detector: WindowDetector(), mode: .normal)
        self.selectionGlobalRect = selRect
        self.detectedRegion = nil
        self.sessionPhase = .selected
        self.updateToolbarVisibilityAndPosition()
        self.refreshAllCanvases()
    }

    private func presentOverlays(with snapshots: [DisplaySnapshot], detector: WindowDetector, mode: SnipLaunchMode) {
        self.windowDetector = detector
        self.history.replaceAllWithoutUndo([])
        self.toolbarVM.clearActiveDrawingTool()
        self.toolbarVM.isRecordingBarVisible = false
        self.toolbarVM.isLongShotBarVisible = false
        self.toolbarVM.canUndo = false
        self.toolbarVM.canRedo = false
        self.selectedAnnotationID = nil
        self.draftAnnotation = nil
        self.dragOp = .none
        self.isToolbarHiddenBySpace = false
        self.transientDetectUIElementsOverride = nil
        self.cursorGlobalPoint = NSEvent.mouseLocation
        self.historyReplayIndex = SnipHistoryStore.shared.records.count
        if let firstSnap = snapshots.first {
            self.activeCapturedDisplayID = firstSnap.displayID
        }
        mountOverlayWindows(for: snapshots)

        if mode == .customLastRegion, let lastRect = SnipHistoryStore.shared.latestRegion {
            self.selectionGlobalRect = lastRect
            self.detectedRegion = nil
            self.sessionPhase = .selected
        } else {
            self.selectionGlobalRect = nil
            self.sessionPhase = .detecting
            updateDetectedRegion(at: cursorGlobalPoint)
        }

        activateAndShowActiveOverlays()
    }

    private func mountOverlayWindows(for snapshots: [DisplaySnapshot]) {
        tearDownOverlayWindowsOnly()
        var newWindows: [SnipOverlayWindow] = []
        var newViews: [SnipCanvasView] = []
        for snap in snapshots {
            let canvas = SnipCanvasView(snapshot: snap, prefs: prefs)
            canvas.delegate = self
            let win = SnipOverlayWindow(snapshot: snap, canvasView: canvas)
            newWindows.append(win)
            newViews.append(canvas)
        }
        self.overlays = newWindows
        self.canvasViews = newViews
    }

    /// Deterministic test entry point that mounts a live `SnipSessionController` session with pre-rendered
    /// `DisplaySnapshot`s and `WindowDetector` (used by brute-force stability & hotkey chaos tests).
    public func startSyntheticSnipForTesting(
        snapshots: [DisplaySnapshot],
        detector: WindowDetector,
        mode: SnipLaunchMode = .normal
    ) {
        if isSnipping {
            endSnip()
        }
        guard !snapshots.isEmpty else { return }
        let shouldHidePins = prefs.config.hidePinsDuringSnip
        if shouldHidePins {
            PinManager.shared.setTemporarilyHiddenForSnip(true)
        }
        self.isEndingSnip = false
        self.isSyntheticTestSession = true
        self.isSnipping = true
        self.launchMode = mode
        self.captureGeneration &+= 1
        self.presentOverlays(with: snapshots, detector: detector, mode: mode)
    }

    private func setSnipCursorHidden(_ hidden: Bool) {
        if hidden {
            if !isCursorHiddenBySnip {
                NSCursor.hide()
                isCursorHiddenBySnip = true
            }
        } else {
            if isCursorHiddenBySnip {
                NSCursor.unhide()
                isCursorHiddenBySnip = false
            }
        }
    }

    private func activateAndShowActiveOverlays() {
        NSApp.activate(ignoringOtherApps: true)
        for win in overlays {
            win.orderFrontRegardless()
        }
        if let activeWin = overlays.first(where: { $0.snapshot.screenFrame.contains(cursorGlobalPoint) }) ?? overlays.first {
            activeWin.makeKeyAndOrderFront(nil)
            activeWin.makeFirstResponder(activeWin.contentView)
        }

        if prefs.config.completelyDisableCursor {
            setSnipCursorHidden(true)
        } else {
            setSnipCursorHidden(false)
            NSCursor.crosshair.set()
        }

        updateToolbarVisibilityAndPosition()
        refreshAllCanvases()
    }

    private func tearDownOverlayWindowsOnly() {
        for cv in canvasViews {
            cv.discardInlineText()
            cv.releaseCachedFilterImages()
            cv.delegate = nil
        }
        for win in overlays {
            win.contentView = nil
            win.orderOut(nil)
            win.close()
        }
        overlays.removeAll()
        canvasViews.removeAll()
    }

    private func installCrossScreenMouseMonitors() {
        removeCrossScreenMouseMonitors()
        guard NSScreen.screens.count > 1 else { return }

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            Task { @MainActor in
                self?.checkCrossScreenCursorMove()
            }
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
            self?.checkCrossScreenCursorMove()
            return event
        }
    }

    private func removeCrossScreenMouseMonitors() {
        if let gm = globalMouseMonitor {
            NSEvent.removeMonitor(gm)
            globalMouseMonitor = nil
        }
        if let lm = localMouseMonitor {
            NSEvent.removeMonitor(lm)
            localMouseMonitor = nil
        }
    }

    /// When the user moves the cursor onto a different monitor during `.detecting` phase,
    /// immediately frees the old screen's snapshot & overlay and captures the newly entered screen!
    private func checkCrossScreenCursorMove() {
        guard isSnipping, sessionPhase == .detecting, case .none = dragOp else { return }
        let mouse = NSEvent.mouseLocation
        guard let hoveredScreen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }),
              let hoveredID = ScreenSnapshotService.displayID(for: hoveredScreen),
              hoveredID != activeCapturedDisplayID else {
            return
        }

        activeCapturedDisplayID = hoveredID
        captureGeneration &+= 1
        let gen = captureGeneration

        // Unmask & release the previous screen's CGImage + IOSurface immediately BEFORE capturing the new screen!
        tearDownOverlayWindowsOnly()
        detectedRegion = nil

        let visiblePinWindowIDs: Set<CGWindowID> = prefs.config.hidePinsDuringSnip
            ? []
            : PinManager.shared.visibleCurrentGroupPinWindowIDs
        let freshDetector = WindowDetector(
            includedOwnWindowIDs: visiblePinWindowIDs,
            warmUpAccessibility: prefs.config.autoDetectUIElements
        )

        Task { @MainActor in
            guard let snap = try? await ScreenSnapshotService.captureDisplay(
                for: hoveredScreen,
                excludingProcessID: ProcessInfo.processInfo.processIdentifier,
                includedOwnWindowIDs: visiblePinWindowIDs,
                prefs: self.prefs
            ) else {
                return
            }
            guard self.isSnipping, self.captureGeneration == gen, self.sessionPhase == .detecting else { return }
            self.windowDetector = freshDetector
            self.activeCapturedDisplayID = snap.displayID
            self.cursorGlobalPoint = NSEvent.mouseLocation
            self.hierarchyDepthIndex = 0
            self.mountOverlayWindows(for: [snap])
            self.updateDetectedRegion(at: self.cursorGlobalPoint)
            self.activateAndShowActiveOverlays()
            GeckoLogger.shared.log("鼠标跨屏移动，已释放旧屏并动态截取当前屏幕: displayID=\(snap.displayID)", level: .verbose, category: "Snip")
        }
    }

    public func endSnip() {
        guard isSnipping, !isEndingSnip else { return }
        isEndingSnip = true
        defer { isEndingSnip = false }

        if let proc = activeSystemSnipProcess {
            activeSystemSnipProcess = nil
            if proc.isRunning {
                proc.terminate()
            }
        }

        for cv in canvasViews {
            cv.discardInlineText()
        }
        setSnipCursorHidden(false)
        NSCursor.arrow.set()
        HotkeyManager.shared.unregisterTransientEscape()
        HotkeyManager.shared.unregisterTransientLongShotKeys()

        if RecordingSessionController.shared.isSessionOpen {
            RecordingSessionController.shared.cancelSession(notifyCollapse: false)
        }
        if LongScreenshotController.shared.isSessionActive {
            LongScreenshotController.shared.stopSession()
        }
        toolbarVM.isRecordingBarVisible = false
        toolbarVM.isLongShotBarVisible = false
        removeCrossScreenMouseMonitors()
        captureGeneration &+= 1
        activeCapturedDisplayID = nil

        toolbarWindow?.contentView = nil
        toolbarWindow?.orderOut(nil)
        toolbarWindow?.close()
        toolbarWindow = nil

        OCRResultWindowController.shared.dismissIfAttachedToSnip()
        tearDownOverlayWindowsOnly()
        windowDetector = nil
        selectionGlobalRect = nil
        detectedRegion = nil
        draftAnnotation = nil
        selectedAnnotationID = nil
        dragOp = .none
        isSyntheticTestSession = false
        isSnipping = false
        PinManager.shared.setTemporarilyHiddenForSnip(false)
    }

    /// Triggered when global `F3` is pressed while snipping is active!
    public func pinCurrentSelectionIfSnipping() -> Bool {
        guard isSnipping else { return false }
        if sessionPhase == .detecting, let det = detectedRegion {
            selectionGlobalRect = det.rect
            sessionPhase = .selected
        }
        guard selectionGlobalRect != nil else { return false }
        performAction(.pinToScreen, exitAfter: true)
        return true
    }

    // MARK: - Toolbar Setup

    private func setupToolbarCallbacks() {
        toolbarVM.onToolSelected = { [weak self] tool in
            guard let self = self else { return }
            GeckoLogger.shared.log("切换标注工具: \(tool?.rawValue ?? "none")", level: .debug, category: "Snip")
            self.commitAllInlineText()
            if tool != nil {
                if self.toolbarVM.isLongShotBarVisible {
                    LongScreenshotController.shared.stopSession()
                    self.toolbarVM.isLongShotBarVisible = false
                }
                self.selectedAnnotationID = nil
            }
            self.syncVideoOverlayPassThrough()
            if tool != nil && self.toolbarVM.isRecordingBarVisible {
                NSApp.activate(ignoringOtherApps: true)
                self.refocusActiveOverlay()
            }
            self.updateToolbarVisibilityAndPosition()
            self.refreshAllCanvases()
        }
        toolbarVM.onStyleChanged = { [weak self] newStyle in
            guard let self = self else { return }
            if let selID = self.selectedAnnotationID {
                self.history.updateItem(id: selID, transform: { $0.style = newStyle }, recordUndo: true)
            }
            self.updateToolbarVisibilityAndPosition()
            self.refreshAllCanvases()
        }
        toolbarVM.onUndo = { [weak self] in
            self?.commitAllInlineText()
            _ = self?.history.undo()
        }
        toolbarVM.onRedo = { [weak self] in
            self?.commitAllInlineText()
            _ = self?.history.redo()
        }
        toolbarVM.onLongShot = { [weak self] in
            self?.toggleEmbeddedLongShotBar()
        }
        toolbarVM.onRecord = { [weak self] in
            self?.toggleEmbeddedRecordingBar()
        }
        toolbarVM.onOCR = { [weak self] in
            // Keep snip overlay open and dock OCR side-panel to the right of selection!
            self?.performAction(.ocr, exitAfter: false)
        }
        toolbarVM.onPin = { [weak self] in
            self?.performAction(.pinToScreen, exitAfter: true)
        }
        toolbarVM.onSave = { [weak self] in
            self?.performAction(.saveAs, exitAfter: true)
        }
        toolbarVM.onCancel = { [weak self] in
            self?.requestCancelSnip()
        }
        toolbarVM.onConfirmCopy = { [weak self] in
            self?.performAction(.copyToClipboard, exitAfter: true)
        }
    }

    private func updateToolbarVisibilityAndPosition() {
        guard isSnipping, !isEndingSnip, sessionPhase == .selected, !isToolbarHiddenBySpace, let selRect = selectionGlobalRect, selRect.width >= 4, selRect.height >= 4 else {
            toolbarWindow?.orderOut(nil)
            return
        }
        if toolbarWindow == nil {
            toolbarWindow = SnipToolbarWindow(viewModel: toolbarVM)
        }
        let targetScreen = overlays.first(where: { $0.snapshot.screenFrame.intersects(selRect) })?.snapshot.screenFrame
            ?? NSScreen.main?.frame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        toolbarWindow?.reposition(near: selRect, on: targetScreen)
        toolbarWindow?.orderFrontRegardless()
        if toolbarVM.isRecordingBarVisible {
            RecordingSessionController.shared.updateRegion(selRect)
        }
        if toolbarVM.isLongShotBarVisible {
            LongScreenshotController.shared.repositionPreview(alongside: selRect)
        }
        OCRResultWindowController.shared.repositionAlongsideSnipSelection(selRect)
    }

    // MARK: - SnipCanvasDelegate Implementation

    public func canvasDidMoveMouse(to globalPoint: NSPoint, on snapshot: DisplaySnapshot) {
        cursorGlobalPoint = globalPoint
        if sessionPhase == .detecting {
            hierarchyDepthIndex = 0
            updateDetectedRegion(at: globalPoint)
        } else if sessionPhase == .selected, let sel = selectionGlobalRect {
            updateCursorAppearance(at: globalPoint, selectionRect: sel)
        }
        refreshAllCanvases()
    }

    public func canvasDidMouseDown(at globalPoint: NSPoint, flags: NSEvent.ModifierFlags, clickCount: Int, on snapshot: DisplaySnapshot) {
        cursorGlobalPoint = globalPoint

        // Double-click inside active selection triggers configured double-click action (when no drawing tool is active)
        if clickCount == 2,
           sessionPhase == .selected,
           toolbarVM.activeTool == nil,
           let sel = selectionGlobalRect,
           sel.contains(globalPoint) {
            performAction(prefs.config.snipDoubleClickAction, exitAfter: prefs.config.snipDoubleClickExit)
            return
        }

        switch sessionPhase {
        case .detecting:
            dragOp = .creatingSelection(anchorGlobal: globalPoint)

        case .selecting:
            break

        case .selected:
            guard let sel = selectionGlobalRect else {
                dragOp = .creatingSelection(anchorGlobal: globalPoint)
                return
            }

            let selLocalPoint = CGPoint(x: globalPoint.x - sel.minX, y: globalPoint.y - sel.minY)

            // 1. If a drawing tool is active and click is inside selection:
            if let tool = toolbarVM.activeTool, sel.contains(globalPoint) {
                // Keep toolbar motionless! Only hide temporarily if not in video mode AND cursor actually hits toolbar frame.
                if !toolbarVM.isRecordingBarVisible, let tbFrame = toolbarWindow?.frame, tbFrame.contains(globalPoint) {
                    toolbarWindow?.orderOut(nil)
                }
                if tool == .text {
                    NSApp.activate(ignoringOtherApps: true)
                    // Check if clicking an existing text annotation to re-edit it
                    if let existingText = history.items.reversed().first(where: { $0.tool == .text && $0.hitTest(at: selLocalPoint) }),
                       let canvas = canvasViews.first(where: { $0.snapshot.displayID == snapshot.displayID }) {
                        canvas.window?.makeKeyAndOrderFront(nil)
                        let initial = existingText.text
                        let anchor = existingText.startPoint
                        history.removeItem(id: existingText.id)
                        updateToolbarVisibilityAndPosition()
                        canvas.beginInlineTextEditing(atSelectionLocal: anchor, initialText: initial, style: toolbarVM.style, selectionGlobalRect: sel)
                        return
                    }
                    if let canvas = canvasViews.first(where: { $0.snapshot.displayID == snapshot.displayID }) {
                        canvas.window?.makeKeyAndOrderFront(nil)
                        updateToolbarVisibilityAndPosition()
                        canvas.beginInlineTextEditing(atSelectionLocal: selLocalPoint, style: toolbarVM.style, selectionGlobalRect: sel)
                    }
                    return
                } else if tool == .counter {
                    let badge = AnnotationItem(
                        tool: .counter,
                        style: toolbarVM.style,
                        startPoint: selLocalPoint,
                        endPoint: selLocalPoint,
                        counterNumber: history.nextCounterNumber
                    )
                    history.append(badge)
                    updateToolbarVisibilityAndPosition()
                    return
                } else {
                    draftAnnotation = AnnotationItem(
                        tool: tool,
                        style: toolbarVM.style,
                        startPoint: selLocalPoint,
                        endPoint: selLocalPoint,
                        points: [selLocalPoint]
                    )
                    dragOp = .drawingAnnotation
                    refreshAllCanvases()
                    return
                }
            }

            // 2. Hit-test 8 resize handles first
            if prefs.config.showAnchors,
               toolbarVM.activeTool == nil,
               let handle = SnipCanvasView.hitTestHandle(at: globalPoint, in: sel, tolerance: 14.0) {
                toolbarWindow?.orderOut(nil)
                dragOp = .resizingSelection(handle: handle, initialRect: sel)
                return
            }

            // 3. Hit-test existing vector/text/counter annotations for dragging / selection
            if sel.contains(globalPoint),
               let hitItem = history.items.reversed().first(where: { $0.hitTest(at: selLocalPoint) }) {
                if clickCount == 2 && hitItem.tool == .text,
                   let canvas = canvasViews.first(where: { $0.snapshot.displayID == snapshot.displayID }) {
                    let txt = hitItem.text
                    let pt = hitItem.startPoint
                    let st = hitItem.style
                    history.removeItem(id: hitItem.id)
                    canvas.beginInlineTextEditing(atSelectionLocal: pt, initialText: txt, style: st, selectionGlobalRect: sel)
                    return
                }
                selectedAnnotationID = hitItem.id
                history.pushUndoSnapshot()
                dragOp = .movingAnnotation(id: hitItem.id, lastLocalPoint: selLocalPoint)
                refreshAllCanvases()
                return
            }

            selectedAnnotationID = nil

            // 4. Drag inside selection moves the selection box (if no annotations yet, or plain selection mode)
            if sel.contains(globalPoint) {
                toolbarWindow?.orderOut(nil)
                dragOp = .movingSelection(initialRect: sel, startGlobal: globalPoint)
            } else if toolbarVM.activeTool == nil {
                // Click outside selection starts a new selection
                toolbarWindow?.orderOut(nil)
                history.replaceAllWithoutUndo([])
                dragOp = .creatingSelection(anchorGlobal: globalPoint)
            }
        }
    }

    public func canvasDidMouseDrag(to globalPoint: NSPoint, flags: NSEvent.ModifierFlags, on snapshot: DisplaySnapshot) {
        cursorGlobalPoint = globalPoint

        switch dragOp {
        case .none:
            break

        case .creatingSelection(let anchor):
            let dx = globalPoint.x - anchor.x
            let dy = globalPoint.y - anchor.y
            if hypot(dx, dy) >= 2.0 || sessionPhase == .selecting {
                sessionPhase = .selecting
                var endPt = globalPoint
                if flags.contains(.shift) {
                    let side = max(abs(dx), abs(dy))
                    endPt = NSPoint(
                        x: anchor.x + (dx >= 0 ? side : -side),
                        y: anchor.y + (dy >= 0 ? side : -side)
                    )
                }
                let rawRect = NSRect(
                    x: min(anchor.x, endPt.x),
                    y: min(anchor.y, endPt.y),
                    width: abs(endPt.x - anchor.x),
                    height: abs(endPt.y - anchor.y)
                )
                selectionGlobalRect = rawRect.intersection(snapshot.screenFrame)
                refreshAllCanvases()
            }

        case .movingSelection(let initialRect, let startGlobal):
            let deltaX = round(globalPoint.x - startGlobal.x)
            let deltaY = round(globalPoint.y - startGlobal.y)
            var moved = initialRect.offsetBy(dx: deltaX, dy: deltaY)
            let bounds = snapshot.screenFrame
            moved.origin.x = max(bounds.minX, min(bounds.maxX - moved.width, moved.origin.x))
            moved.origin.y = max(bounds.minY, min(bounds.maxY - moved.height, moved.origin.y))
            selectionGlobalRect = moved
            refreshAllCanvases()

        case .resizingSelection(let handle, let initialRect):
            var minX = initialRect.minX
            var maxX = initialRect.maxX
            var minY = initialRect.minY
            var maxY = initialRect.maxY

            switch handle {
            case .topLeft:     minX = globalPoint.x; maxY = globalPoint.y
            case .top:         maxY = globalPoint.y
            case .topRight:    maxX = globalPoint.x; maxY = globalPoint.y
            case .left:        minX = globalPoint.x
            case .right:       maxX = globalPoint.x
            case .bottomLeft:  minX = globalPoint.x; minY = globalPoint.y
            case .bottom:      minY = globalPoint.y
            case .bottomRight: maxX = globalPoint.x; minY = globalPoint.y
            }

            let updated = NSRect(
                x: min(minX, maxX),
                y: min(minY, maxY),
                width: max(2, abs(maxX - minX)),
                height: max(2, abs(maxY - minY))
            ).intersection(snapshot.screenFrame)
            if !updated.isNull {
                selectionGlobalRect = updated.integral
            }
            refreshAllCanvases()

        case .drawingAnnotation:
            guard var draft = draftAnnotation, let sel = selectionGlobalRect else { break }
            var localPt = CGPoint(
                x: max(0, min(sel.width, globalPoint.x - sel.minX)),
                y: max(0, min(sel.height, globalPoint.y - sel.minY))
            )

            if flags.contains(.shift) {
                let dx = localPt.x - draft.startPoint.x
                let dy = localPt.y - draft.startPoint.y
                switch draft.tool {
                case .rectangle, .ellipse:
                    let side = max(abs(dx), abs(dy))
                    localPt = CGPoint(
                        x: draft.startPoint.x + (dx >= 0 ? side : -side),
                        y: draft.startPoint.y + (dy >= 0 ? side : -side)
                    )
                case .line, .arrow:
                    let angle = atan2(dy, dx)
                    let snappedAngle = round(angle / (.pi / 4.0)) * (.pi / 4.0)
                    let dist = hypot(dx, dy)
                    localPt = CGPoint(
                        x: draft.startPoint.x + cos(snappedAngle) * dist,
                        y: draft.startPoint.y + sin(snappedAngle) * dist
                    )
                case .marker:
                    if abs(dx) >= abs(dy) {
                        localPt.y = draft.startPoint.y
                    } else {
                        localPt.x = draft.startPoint.x
                    }
                    draft.points = [draft.startPoint, localPt]
                default:
                    break
                }
            }

            draft.endPoint = localPt
            if draft.tool == .pencil || draft.tool == .eraser || (draft.tool == .marker && !flags.contains(.shift)) || (draft.tool == .mosaic && draft.style.mosaicAreaMode == .brush) {
                if let last = draft.points.last, hypot(localPt.x - last.x, localPt.y - last.y) >= 1.5 {
                    draft.points.append(localPt)
                }
            }
            draftAnnotation = draft
            refreshAllCanvases()

        case .movingAnnotation(let id, let lastLocal):
            guard let sel = selectionGlobalRect else { break }
            let currLocal = CGPoint(x: globalPoint.x - sel.minX, y: globalPoint.y - sel.minY)
            let delta = CGSize(width: currLocal.x - lastLocal.x, height: currLocal.y - lastLocal.y)
            history.updateItem(id: id, transform: { item in
                item = item.translated(by: delta)
            }, recordUndo: false)
            dragOp = .movingAnnotation(id: id, lastLocalPoint: currLocal)
        }
    }

    public func canvasDidMouseUp(at globalPoint: NSPoint, flags: NSEvent.ModifierFlags, on snapshot: DisplaySnapshot) {
        defer { dragOp = .none }

        switch dragOp {
        case .creatingSelection:
            if sessionPhase == .detecting {
                // Single click without drag -> lock detected window/UI element!
                if let det = detectedRegion {
                    selectionGlobalRect = det.rect
                    sessionPhase = .selected
                }
            } else if sessionPhase == .selecting {
                if let sel = selectionGlobalRect, sel.width >= 3, sel.height >= 3 {
                    sessionPhase = .selected
                } else {
                    selectionGlobalRect = nil
                    sessionPhase = .detecting
                    updateDetectedRegion(at: globalPoint)
                }
            }

            if sessionPhase == .selected, let sel = selectionGlobalRect {
                isToolbarHiddenBySpace = false
                SnipHistoryStore.shared.pushRegion(sel, maxRegions: prefs.config.maxHistoryRegions)
                if launchMode == .autoCopyOnSelect {
                    performAction(.copyToClipboard, exitAfter: true)
                    return
                }
            }

        case .drawingAnnotation:
            if let draft = draftAnnotation {
                let hasExtent = draft.tool == .eraser
                    ? !draft.points.isEmpty
                    : (draft.geometricRect.width >= 2 || draft.geometricRect.height >= 2 || draft.points.count >= 2)
                if hasExtent {
                    history.append(draft)
                }
            }
            draftAnnotation = nil

        default:
            break
        }

        updateToolbarVisibilityAndPosition()
        refreshAllCanvases()
    }

    /// Snipaste layered right-click backout!
    public func canvasDidRightMouseDown(at globalPoint: NSPoint, on snapshot: DisplaySnapshot) {
        if toolbarVM.activeTool != nil {
            toolbarVM.clearActiveDrawingTool()
            return
        }
        if toolbarVM.isRecordingBarVisible {
            RecordingSessionController.shared.cancelSession(notifyCollapse: false)
            collapseEmbeddedRecordingBar()
            return
        }
        if toolbarVM.isLongShotBarVisible {
            LongScreenshotController.shared.stopSession()
            collapseEmbeddedLongShotBar()
            return
        }
        if selectedAnnotationID != nil {
            selectedAnnotationID = nil
            refreshAllCanvases()
            return
        }
        if sessionPhase == .selected {
            history.replaceAllWithoutUndo([])
            selectionGlobalRect = nil
            sessionPhase = .detecting
            updateDetectedRegion(at: globalPoint)
            updateToolbarVisibilityAndPosition()
            refreshAllCanvases()
            return
        }
        requestCancelSnip()
    }

    public func canvasDidMiddleMouseDown(at globalPoint: NSPoint, on snapshot: DisplaySnapshot) {
        if sessionPhase == .detecting, let det = detectedRegion {
            selectionGlobalRect = det.rect
            sessionPhase = .selected
        }
        guard selectionGlobalRect != nil else { return }
        performAction(prefs.config.snipMiddleClickAction, exitAfter: prefs.config.snipMiddleClickExit)
    }

    public func canvasDidScrollWheel(deltaY: CGFloat, at globalPoint: NSPoint, on snapshot: DisplaySnapshot) {
        guard !prefs.config.disableSnipScrollWheel else { return }

        if sessionPhase == .detecting {
            // Zoom between finest UI control <-> parent container <-> window <-> full screen!
            guard !hierarchyCache.isEmpty, abs(deltaY) >= 0.05 else { return }
            if deltaY > 0 {
                hierarchyDepthIndex = max(0, hierarchyDepthIndex - 1)
            } else {
                hierarchyDepthIndex = min(hierarchyCache.count - 1, hierarchyDepthIndex + 1)
            }
            detectedRegion = hierarchyCache[hierarchyDepthIndex]
            refreshAllCanvases()
        } else if toolbarVM.activeTool != nil {
            toolbarVM.adjustSizeByScroll(delta: deltaY)
            refreshAllCanvases()
        }
    }

    public func canvasDidFlagsChanged(event: NSEvent, on snapshot: DisplaySnapshot) {
        let shiftNow = event.modifierFlags.contains(.shift)
        if shiftNow && !previousShiftDown, case .none = dragOp {
            // Toggle RGB <-> HEX format in magnifier!
            prefs.config.colorFormat.toggle()
            refreshAllCanvases()
        }
        previousShiftDown = shiftNow
    }

    public func canvasDidKeyDown(event: NSEvent, on snapshot: DisplaySnapshot) {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let hasCmdOrCtrl = flags.contains(.command) || flags.contains(.control)
        let keyCode = Int(event.keyCode)

        // Esc -> progressive step-back (text editor -> active tool -> collapse video sub-bar -> exit snip!)
        if keyCode == kVK_Escape {
            handleProgressiveEscape()
            return
        }

        // Return / Enter -> configured enter key action
        if keyCode == kVK_Return || keyCode == kVK_ANSI_KeypadEnter {
            if sessionPhase == .detecting, let det = detectedRegion {
                selectionGlobalRect = det.rect
                sessionPhase = .selected
            }
            if selectionGlobalRect != nil {
                performAction(prefs.config.snipEnterKeyAction, exitAfter: prefs.config.snipEnterKeyExit)
            }
            return
        }

        // Delete / Backspace -> remove selected annotation
        if keyCode == kVK_Delete || keyCode == kVK_ForwardDelete {
            if let selID = selectedAnnotationID {
                history.removeItem(id: selID)
                selectedAnnotationID = nil
                return
            }
        }

        // F3 inside snip -> Pin directly!
        if keyCode == kVK_F3 {
            _ = pinCurrentSelectionIfSnipping()
            return
        }

        // Custom In-App Print Shortcut (`首选项 -> 控制 -> 应用内快捷键 -> 打印`)
        if prefs.config.inAppPrintHotkey.matches(event: event) {
            printCurrentSelection()
            return
        }

        // Custom In-App Annotation Tool Shortcuts (`首选项 -> 控制 -> 应用内快捷键 -> 标注工具`)
        if let matchedTool = prefs.matchedAnnotationTool(for: event) {
            if sessionPhase == .detecting, let det = detectedRegion {
                selectionGlobalRect = det.rect
                sessionPhase = .selected
            }
            if sessionPhase == .selected {
                isToolbarHiddenBySpace = false
                toolbarVM.activateOrToggleTool(matchedTool)
                updateToolbarVisibilityAndPosition()
                refreshAllCanvases()
            }
            return
        }

        // Snipaste `Tab`: switch paired sub-tool (Rect⇄Ellipse, Arrow⇄Line, Mosaic⇄Blur) when editing,
        // or toggle Window Detection ⇄ UI Element Detection when in detecting phase!
        if !hasCmdOrCtrl && keyCode == kVK_Tab {
            if toolbarVM.activeTool != nil {
                _ = toolbarVM.togglePairedSubTool()
                return
            } else if sessionPhase == .detecting {
                let current = transientDetectUIElementsOverride ?? prefs.config.autoDetectUIElements
                transientDetectUIElementsOverride = !current
                if transientDetectUIElementsOverride == true && !PermissionsManager.hasAccessibilityPermission {
                    _ = PermissionsManager.requestAccessibilityPermission(prompt: true)
                }
                updateDetectedRegion(at: cursorGlobalPoint)
                refreshAllCanvases()
                return
            }
        }

        // Snipaste `Space`: show / hide annotation toolbar (`paint bar`) during selection!
        if !hasCmdOrCtrl && keyCode == kVK_Space {
            if sessionPhase == .selected {
                isToolbarHiddenBySpace.toggle()
                updateToolbarVisibilityAndPosition()
                return
            }
        }

        // Snipaste `1` / `2` or `[` / `]`: decrease / increase current tool's independent pen width!
        if !hasCmdOrCtrl && toolbarVM.activeTool != nil {
            if keyCode == kVK_ANSI_1 || keyCode == kVK_ANSI_LeftBracket {
                toolbarVM.adjustSizeByScroll(delta: -1)
                refreshAllCanvases()
                return
            }
            if keyCode == kVK_ANSI_2 || keyCode == kVK_ANSI_RightBracket {
                toolbarVM.adjustSizeByScroll(delta: 1)
                refreshAllCanvases()
                return
            }
        }

        // Cmd/Ctrl shortcuts
        if hasCmdOrCtrl {
            let hasShift = flags.contains(.shift)
            switch keyCode {
            case kVK_ANSI_C:
                if prefs.config.ignoreSimulatedCopy,
                   let cgEv = event.cgEvent {
                    let srcPID = cgEv.getIntegerValueField(.eventSourceUnixProcessID)
                    if srcPID > 0 && srcPID != Int64(ProcessInfo.processInfo.processIdentifier) {
                        GeckoLogger.shared.log("已忽略外部进程 (PID=\(srcPID)) 模拟发送的复制指令", level: .debug, category: "Snip")
                        return
                    }
                }
                performAction(.copyToClipboard, exitAfter: true)
                return
            case kVK_ANSI_T:
                // Snipaste `Ctrl+T` / macOS `⌘T` -> Pin to screen!
                _ = pinCurrentSelectionIfSnipping()
                return
            case kVK_ANSI_S:
                performAction(hasShift ? .quickSave : .saveAs, exitAfter: true)
                return
            case kVK_ANSI_O:
                guard prefs.config.enableOCR else { return }
                performAction(.ocr, exitAfter: false)
                return
            case kVK_ANSI_Z:
                if hasShift {
                    _ = history.redo()
                } else {
                    _ = history.undo()
                }
                return
            case kVK_ANSI_Y:
                _ = history.redo()
                return
            case kVK_ANSI_A:
                selectionGlobalRect = snapshot.screenFrame
                sessionPhase = .selected
                updateToolbarVisibilityAndPosition()
                refreshAllCanvases()
                return
            default:
                break
            }
        }

        // Plain `L` (without Cmd/Ctrl) -> toggle PixPin-style Long / Scrolling Screenshot!
        if !hasCmdOrCtrl && keyCode == kVK_ANSI_L {
            guard prefs.config.enableLongScreenshot else { return }
            toggleEmbeddedLongShotBar()
            return
        }

        // Plain `G` (without Cmd/Ctrl) -> toggle embedded Video/GIF Recording sub-bar right below primary toolbar!
        if !hasCmdOrCtrl && keyCode == kVK_ANSI_G {
            guard prefs.config.enableVideoRecording else { return }
            toggleEmbeddedRecordingBar()
            return
        }

        // Plain `C` (without Cmd/Ctrl) -> copy pixel color under cursor & exit!
        if !hasCmdOrCtrl && keyCode == kVK_ANSI_C {
            let targetSnap = overlays.first(where: { $0.snapshot.screenFrame.contains(cursorGlobalPoint) })?.snapshot ?? snapshot
            let rgb = targetSnap.colorAt(globalAppKitPoint: cursorGlobalPoint)
            let formatted = prefs.formatPixelColor(rgb)
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(formatted, forType: .string)
            endSnip()
            return
        }

        // `,` and `.` -> Snipaste History Replay!
        if !hasCmdOrCtrl && (keyCode == kVK_ANSI_Comma || keyCode == kVK_ANSI_Period) {
            replayHistory(backward: keyCode == kVK_ANSI_Comma)
            return
        }

        // Snipaste `R` -> set snipping area to the same as last successful snip!
        if !hasCmdOrCtrl && toolbarVM.activeTool == nil && keyCode == kVK_ANSI_R {
            if let lastRect = SnipHistoryStore.shared.latestRegion {
                selectionGlobalRect = lastRect
                sessionPhase = .selected
                isToolbarHiddenBySpace = false
                updateToolbarVisibilityAndPosition()
                refreshAllCanvases()
            }
            return
        }

        // Snipaste `` ` `` -> show/hide auxiliary lines while snipping
        if !hasCmdOrCtrl && keyCode == kVK_ANSI_Grave {
            prefs.config.disableAuxiliaryLines.toggle()
            refreshAllCanvases()
            return
        }

        // Snipaste `W / A / S / D` -> move cursor by 1 pixel in detecting mode!
        if !hasCmdOrCtrl && sessionPhase == .detecting && !toolbarVM.isLongShotBarVisible {
            switch keyCode {
            case kVK_ANSI_W:
                handleArrowKey(keyCode: kVK_UpArrow, flags: [], snapshot: snapshot)
                return
            case kVK_ANSI_S:
                handleArrowKey(keyCode: kVK_DownArrow, flags: [], snapshot: snapshot)
                return
            case kVK_ANSI_A:
                handleArrowKey(keyCode: kVK_LeftArrow, flags: [], snapshot: snapshot)
                return
            case kVK_ANSI_D:
                handleArrowKey(keyCode: kVK_RightArrow, flags: [], snapshot: snapshot)
                return
            default:
                break
            }
        }

        // Arrow keys: 1px precision move / resize (or 1px cursor nudge in detecting mode)
        if [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow].contains(keyCode) {
            handleArrowKey(keyCode: keyCode, flags: flags, snapshot: snapshot)
            return
        }
    }

    public func canvasDidCommitInlineText(_ text: String, at selectionLocalTopLeft: CGPoint) {
        let item = AnnotationItem(
            tool: .text,
            style: toolbarVM.style,
            startPoint: selectionLocalTopLeft,
            endPoint: selectionLocalTopLeft,
            text: text
        )
        history.append(item)
        updateToolbarVisibilityAndPosition()
    }

    // MARK: - Helpers & Actions

    private func updateDetectedRegion(at globalPoint: NSPoint) {
        guard let detector = windowDetector else { return }
        let targetScreen = overlays.first(where: { $0.snapshot.screenFrame.contains(globalPoint) })?.snapshot.screenFrame
            ?? NSScreen.main?.frame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let chain = detector.hierarchy(
            at: globalPoint,
            on: targetScreen,
            detectWindows: prefs.config.autoDetectWindows,
            detectUIElements: transientDetectUIElementsOverride ?? prefs.config.autoDetectUIElements
        )
        self.hierarchyCache = chain
        let idx = max(0, min(chain.count - 1, hierarchyDepthIndex))
        self.detectedRegion = chain.isEmpty ? nil : chain[idx]
    }

    private func handleArrowKey(keyCode: Int, flags: NSEvent.ModifierFlags, snapshot: DisplaySnapshot) {
        let dx: CGFloat = (keyCode == kVK_LeftArrow) ? -1 : ((keyCode == kVK_RightArrow) ? 1 : 0)
        let dy: CGFloat = (keyCode == kVK_DownArrow) ? -1 : ((keyCode == kVK_UpArrow) ? 1 : 0)

        if sessionPhase == .detecting {
            // Warp mouse cursor by 1 pixel for exact pixel color picking (and clear macOS's 250ms post-warp suppression)!
            let nextAppKit = NSPoint(x: cursorGlobalPoint.x + dx, y: cursorGlobalPoint.y + dy)
            if !isSyntheticTestSession {
                let cgPt = CoordinateConverter.appKitPointToCG(nextAppKit)
                CGWarpMouseCursorPosition(cgPt)
                CGAssociateMouseAndMouseCursorPosition(1)
            }
            cursorGlobalPoint = nextAppKit
            updateDetectedRegion(at: nextAppKit)
            refreshAllCanvases()
            return
        }

        guard var sel = selectionGlobalRect else { return }
        let hasCmdOrCtrl = flags.contains(.command) || flags.contains(.control)
        let hasShift = flags.contains(.shift)

        if hasShift {
            // Shrink edge inward by 1px (Snipaste behavior)
            if dx > 0 { sel.origin.x += 1; sel.size.width = max(2, sel.width - 1) }
            if dx < 0 { sel.size.width = max(2, sel.width - 1) }
            if dy > 0 { sel.origin.y += 1; sel.size.height = max(2, sel.height - 1) }
            if dy < 0 { sel.size.height = max(2, sel.height - 1) }
        } else if hasCmdOrCtrl {
            // Expand edge outward by 1px (Snipaste behavior)
            if dx < 0 { sel.origin.x -= 1; sel.size.width += 1 }
            if dx > 0 { sel.size.width += 1 }
            if dy < 0 { sel.origin.y -= 1; sel.size.height += 1 }
            if dy > 0 { sel.size.height += 1 }
        } else {
            sel = sel.offsetBy(dx: dx, dy: dy)
        }

        selectionGlobalRect = sel.intersection(snapshot.screenFrame)
        updateToolbarVisibilityAndPosition()
        refreshAllCanvases()
    }

    private func replayHistory(backward: Bool) {
        let records = SnipHistoryStore.shared.records
        let shouldLoop = prefs.config.loopHistoryRegions
        if !records.isEmpty {
            if backward {
                if historyReplayIndex > 0 {
                    historyReplayIndex -= 1
                } else if shouldLoop {
                    historyReplayIndex = records.count - 1
                } else {
                    historyReplayIndex = 0
                }
            } else {
                if historyReplayIndex + 1 < records.count {
                    historyReplayIndex += 1
                } else if shouldLoop {
                    historyReplayIndex = 0
                } else {
                    historyReplayIndex = records.count - 1
                }
            }
            guard records.indices.contains(historyReplayIndex) else { return }
            let rec = records[historyReplayIndex]
            if let histCG = rec.loadFullScreenCGImage() {
                let histSnap = DisplaySnapshot(
                    displayID: rec.displayID,
                    screenFrame: rec.screenFrame,
                    scaleFactor: rec.scaleFactor,
                    cgImage: histCG,
                    colorSpaceOption: prefs.config.magnifierColorSpace
                )
                activeCapturedDisplayID = rec.displayID
                mountOverlayWindows(for: [histSnap])
                for win in overlays {
                    win.orderFrontRegardless()
                }
                if let activeWin = overlays.first {
                    activeWin.makeKeyAndOrderFront(nil)
                    activeWin.makeFirstResponder(activeWin.contentView)
                }
            }
            selectionGlobalRect = rec.selectionGlobalRect
            history.replaceAllWithoutUndo(rec.annotations)
            sessionPhase = .selected
            updateToolbarVisibilityAndPosition()
            refreshAllCanvases()
            return
        }

        // Fallback to historical region list (`maxHistoryRegions` + `loopHistoryRegions`)
        if let steppedRegion = SnipHistoryStore.shared.stepRegion(backward: backward, loop: shouldLoop) {
            selectionGlobalRect = steppedRegion
            sessionPhase = .selected
            updateToolbarVisibilityAndPosition()
            refreshAllCanvases()
        }
    }

    private func requestCancelSnip() {
        if prefs.config.confirmOnEscSnip && !history.items.isEmpty {
            let alert = NSAlert()
            alert.messageText = tr("放弃当前截屏与标注？", "Discard current snip and annotations?")
            alert.informativeText = tr("当前选区包含未保存的标注内容。", "The current selection contains unsaved annotations.")
            alert.addButton(withTitle: tr("退出截屏", "Abort Snip"))
            alert.addButton(withTitle: tr("继续编辑", "Keep Editing"))
            if alert.runModal() != .alertFirstButtonReturn {
                return
            }
        }
        endSnip()
    }

    private func compositeSelectionImage() -> (cgImage: CGImage, rect: NSRect, snapshot: DisplaySnapshot)? {
        commitAllInlineText()
        guard let sel = selectionGlobalRect, sel.width >= 1, sel.height >= 1 else { return nil }
        guard let ownerOverlay = overlays.first(where: { !$0.snapshot.screenFrame.intersection(sel).isNull }) else {
            return nil
        }
        let snap = ownerOverlay.snapshot

        // If Long Screenshot mode is active and has stitched frames, export the full Retina stitched & trimmed image!
        if toolbarVM.isLongShotBarVisible, let stitched = LongScreenshotController.shared.currentFinalCGImage() {
            let scale = max(1.0, snap.scaleFactor)
            let fullLogicalSize = NSSize(
                width: max(16, round(CGFloat(stitched.width) / scale)),
                height: max(16, round(CGFloat(stitched.height) / scale))
            )
            return (stitched, NSRect(origin: sel.origin, size: fullLogicalSize), snap)
        }

        let clippedRect = sel.intersection(snap.screenFrame)
        guard let cropped = snap.crop(globalAppKitRect: clippedRect) else { return nil }
        let composited = ImageCompositor.renderComposite(
            baseCGImage: cropped,
            logicalSize: clippedRect.size,
            annotations: history.items
        )
        return (composited, clippedRect, snap)
    }

    private func recordCurrentSessionToHistory(snapshot: DisplaySnapshot, rect: NSRect) {
        SnipHistoryStore.shared.pushRegion(rect, maxRegions: prefs.config.maxHistoryRegions)
        let rec = SnipHistoryRecord(
            displayID: snapshot.displayID,
            screenFrame: snapshot.screenFrame,
            scaleFactor: snapshot.scaleFactor,
            fullScreenCGImage: snapshot.cgImage,
            selectionGlobalRect: rect,
            annotations: history.items
        )
        SnipHistoryStore.shared.pushRecord(rec, maxRecords: prefs.config.maxHistoryRecords)
    }

    private func triggerAutoSaveIfEnabled(_ cgImage: CGImage) {
        guard prefs.config.autoSaveEnabled else { return }
        _ = try? OutputNaming.saveImageToTemplatePath(
            cgImage,
            pathTemplate: prefs.config.autoSavePathPattern,
            quality: prefs.config.outputImageQuality
        )
    }

    private func performAction(_ action: SnipQuickActionType, exitAfter: Bool) {
        if sessionPhase == .detecting, let det = detectedRegion {
            selectionGlobalRect = det.rect
            sessionPhase = .selected
        }
        guard action != .none, let result = compositeSelectionImage() else {
            if exitAfter { endSnip() }
            return
        }

        GeckoLogger.shared.log(
            "执行截屏动作: action=\(action.rawValue), rect=(\(Int(result.rect.minX)),\(Int(result.rect.minY)) \(Int(result.rect.width))x\(Int(result.rect.height))), annotations=\(history.items.count)",
            level: .normal,
            category: "Snip"
        )

        if exitAfter {
            recordCurrentSessionToHistory(snapshot: result.snapshot, rect: result.rect)
            triggerAutoSaveIfEnabled(result.cgImage)
        }

        switch action {
        case .none:
            break

        case .copyToClipboard:
            let nsImg = NSImage(cgImage: result.cgImage, size: result.rect.size)
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([nsImg])
            if prefs.config.playSoundOnCopy {
                SoundPlayer.play(path: prefs.config.soundFilePath)
            }
            if exitAfter { endSnip() }

        case .pinToScreen:
            var rect = result.rect
            let img = result.cgImage
            let sFrame = result.snapshot.screenFrame
            let maxFitH = max(240, sFrame.height - 90)
            let maxFitW = max(240, sFrame.width - 90)
            if rect.height > maxFitH || rect.width > maxFitW {
                let ratio = min(maxFitW / max(1, rect.width), maxFitH / max(1, rect.height))
                let fitted = NSSize(width: round(rect.width * ratio), height: round(rect.height * ratio))
                rect = NSRect(
                    x: max(sFrame.minX + 16, min(sFrame.maxX - fitted.width - 16, selTopAlignedX(rect))),
                    y: max(sFrame.minY + 24, min(sFrame.maxY - fitted.height - 24, sFrame.midY - fitted.height * 0.5)),
                    width: fitted.width,
                    height: fitted.height
                )
            }
            if exitAfter { endSnip() }
            onPinRequested?(img, rect)

        case .quickSave:
            do {
                let savedURL = try OutputNaming.saveImageToTemplatePath(
                    result.cgImage,
                    pathTemplate: prefs.config.quickSavePathPattern,
                    quality: prefs.config.outputImageQuality
                )
                if prefs.config.playSoundOnQuickSave {
                    SoundPlayer.play(path: prefs.config.soundFilePath)
                }
                if prefs.config.quickSaveShowNotification {
                    OutputNaming.postSaveNotificationIfNeeded(url: savedURL)
                }
            } catch {
                GeckoLogger.shared.log("QuickSave failed: \(error.localizedDescription)")
            }
            if exitAfter { endSnip() }

        case .saveAs:
            let img = result.cgImage
            if exitAfter { endSnip() }
            presentManualSavePanel(for: img)

        case .ocr:
            guard prefs.config.enableOCR else {
                if exitAfter { endSnip() }
                return
            }
            let img = result.cgImage
            let rect = result.rect
            if exitAfter {
                endSnip()
                onOCRRequested?(img, rect, false)
            } else {
                onOCRRequested?(img, rect, true)
            }
        }
    }

    private func presentManualSavePanel(for cgImage: CGImage) {
        let panel = NSSavePanel()
        var suggested = OutputNaming.expandPattern(prefs.config.manualSavePattern)
        if prefs.config.rememberLastImageExtension && !prefs.config.lastUsedImageExtension.isEmpty {
            let base = (suggested as NSString).deletingPathExtension
            suggested = "\(base).\(prefs.config.lastUsedImageExtension)"
        }
        panel.nameFieldStringValue = suggested
        panel.allowedContentTypes = [.png, .jpeg, .tiff]
        panel.canCreateDirectories = true

        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            let ext = url.pathExtension.isEmpty ? "png" : url.pathExtension.lowercased()
            if prefs.config.rememberLastImageExtension {
                prefs.config.lastUsedImageExtension = ext
            }
            if let data = OutputNaming.encodeImage(cgImage, fileExtension: ext, quality: prefs.config.outputImageQuality) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func printCurrentSelection() {
        guard let result = compositeSelectionImage() else { return }
        endSnip()
        let imgView = NSImageView(frame: NSRect(origin: .zero, size: result.rect.size))
        imgView.image = NSImage(cgImage: result.cgImage, size: result.rect.size)
        let op = NSPrintOperation(view: imgView)
        NSApp.activate(ignoringOtherApps: true)
        op.run()
    }

    private func commitAllInlineText() {
        for cv in canvasViews {
            cv.commitInlineTextIfNeeded()
        }
    }

    private func updateCursorAppearance(at globalPoint: NSPoint, selectionRect: NSRect) {
        if toolbarVM.activeTool != nil && selectionRect.contains(globalPoint) {
            NSCursor.crosshair.set()
            return
        }
        if prefs.config.showAnchors, SnipCanvasView.hitTestHandle(at: globalPoint, in: selectionRect, tolerance: 14) != nil {
            NSCursor.crosshair.set()
            return
        }
        if selectionRect.contains(globalPoint) {
            NSCursor.openHand.set()
        } else {
            NSCursor.crosshair.set()
        }
    }

    private func selTopAlignedX(_ rect: NSRect) -> CGFloat {
        selectionGlobalRect?.minX ?? rect.minX
    }

    // MARK: - Embedded Non-Jumping Long Screenshot (Scrolling Capture)

    private func setupEmbeddedLongShotWiring() {
        let ls = LongScreenshotController.shared

        ls.onRequestPin = { [weak self] _, _ in
            self?.performAction(.pinToScreen, exitAfter: true)
        }
        ls.onRequestSave = { [weak self] _ in
            self?.performAction(.saveAs, exitAfter: true)
        }
        ls.onRequestCopyAndExit = { [weak self] _ in
            self?.performAction(.copyToClipboard, exitAfter: true)
        }
        ls.onRequestCloseBar = { [weak self] in
            self?.collapseEmbeddedLongShotBar()
        }
    }

    private func toggleEmbeddedLongShotBar() {
        if toolbarVM.isLongShotBarVisible {
            LongScreenshotController.shared.stopSession()
            collapseEmbeddedLongShotBar()
            return
        }
        guard prefs.config.enableLongScreenshot else { return }

        if toolbarVM.isRecordingBarVisible {
            RecordingSessionController.shared.cancelSession(notifyCollapse: false)
            toolbarVM.isRecordingBarVisible = false
        }

        if sessionPhase == .detecting, let det = detectedRegion {
            selectionGlobalRect = det.rect
            sessionPhase = .selected
        }
        guard let targetRect = selectionGlobalRect, targetRect.width >= 20, targetRect.height >= 20 else { return }

        if !PermissionsManager.hasScreenRecordingPermission {
            let alert = NSAlert()
            alert.messageText = tr("滚动长截图需要开启「录屏」权限", "Screen Recording Permission Required for Long Screenshot")
            alert.informativeText = tr(
                "普通单张选区截图可免此权限使用；长截图需要实时采样滚动画面进行智能拼接，请在「系统设置 → 隐私与安全性 → 录屏与系统录音」中允许 Gecko。",
                "Single static screenshots work without this permission. Scrolling Long Screenshot samples live scrolling frames to stitch them seamlessly—please enable Gecko in System Settings → Privacy & Security → Screen Recording."
            )
            alert.addButton(withTitle: tr("请求并打开系统设置", "Request & Open Settings"))
            alert.addButton(withTitle: tr("取消", "Cancel"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                endSnip()
                _ = PermissionsManager.requestScreenRecordingPermission()
                PermissionsManager.openScreenRecordingSettings()
            } else {
                refocusActiveOverlay()
            }
            return
        }

        toolbarVM.clearActiveDrawingTool()
        toolbarVM.isLongShotBarVisible = true
        OCRResultWindowController.shared.dismissIfAttachedToSnip()
        LongScreenshotController.shared.startSession(region: targetRect)
        syncVideoOverlayPassThrough()
        updateToolbarVisibilityAndPosition()
        refreshAllCanvases()
        GeckoLogger.shared.log("展开内嵌滚动长截图子工具栏与右侧实时预览: rect=\(Int(targetRect.width))x\(Int(targetRect.height))", level: .normal, category: "LongShot")
    }

    private func collapseEmbeddedLongShotBar() {
        guard isSnipping else { return }
        toolbarVM.isLongShotBarVisible = false
        HotkeyManager.shared.unregisterTransientLongShotKeys()
        syncVideoOverlayPassThrough()
        NSApp.activate(ignoringOtherApps: true)
        refocusActiveOverlay()
        updateToolbarVisibilityAndPosition()
        refreshAllCanvases()
    }

    // MARK: - Embedded Non-Jumping Video Recording Bar + Live Annotation Capture

    private func setupEmbeddedRecordingWiring() {
        let rec = RecordingSessionController.shared

        rec.captureContextProvider = { [weak self] in
            guard let self = self, let sel = self.selectionGlobalRect else { return nil }
            var excluded = Set<Int>()
            // Exclude ONLY toolbars/panels—do NOT exclude SnipOverlayWindow so live rectangles, arrows,
            // pencil strokes, marker highlights, text, and path erasing are recorded straight into the video!
            if let tbID = self.toolbarWindow?.windowNumber, tbID > 0 {
                excluded.insert(tbID)
            }
            if let ocrID = OCRResultWindowController.shared.visibleWindowNumber {
                excluded.insert(ocrID)
            }
            if NSColorPanel.shared.isVisible, NSColorPanel.shared.windowNumber > 0 {
                excluded.insert(NSColorPanel.shared.windowNumber)
            }
            return (sel, excluded)
        }

        rec.onStateChanged = { [weak self] _ in
            guard let self = self, self.isSnipping else { return }
            self.syncVideoOverlayPassThrough()
            self.updateToolbarVisibilityAndPosition()
            self.refreshAllCanvases()
        }

        rec.onRequestCollapseVideoBar = { [weak self] in
            guard let self = self, self.isSnipping else { return }
            self.collapseEmbeddedRecordingBar()
        }

        rec.onRecordingCompleted = { [weak self] _ in
            self?.endSnip()
        }
    }

    /// Toggles the embedded Video Recording sub-bar directly underneath the primary screenshot toolbar
    /// with ZERO page jumping—keeping all screenshot & annotation tools live!
    private func toggleEmbeddedRecordingBar() {
        if toolbarVM.isRecordingBarVisible {
            RecordingSessionController.shared.cancelSession(notifyCollapse: false)
            collapseEmbeddedRecordingBar()
            return
        }
        guard prefs.config.enableVideoRecording else { return }
        if toolbarVM.isLongShotBarVisible {
            LongScreenshotController.shared.stopSession()
            toolbarVM.isLongShotBarVisible = false
            HotkeyManager.shared.unregisterTransientLongShotKeys()
        }

        if sessionPhase == .detecting, let det = detectedRegion {
            selectionGlobalRect = det.rect
            sessionPhase = .selected
        }
        guard let targetRect = selectionGlobalRect, targetRect.width >= 16, targetRect.height >= 16 else { return }

        if !PermissionsManager.hasScreenRecordingPermission {
            let alert = NSAlert()
            alert.messageText = tr("录制视频 / GIF 需要开启「录屏」权限", "Screen Recording Permission Required for Video / GIF")
            alert.informativeText = tr(
                "日常静态截图可免此权限直接使用；开启屏幕录制功能需在「系统设置 → 隐私与安全性 → 录屏与系统录音」中允许 Gecko。",
                "Static screenshots work without this permission. To record live Video or GIF, enable Gecko in System Settings → Privacy & Security → Screen & System Audio Recording."
            )
            alert.addButton(withTitle: tr("请求并打开系统设置", "Request & Open Settings"))
            alert.addButton(withTitle: tr("取消", "Cancel"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                endSnip()
                _ = PermissionsManager.requestScreenRecordingPermission()
                PermissionsManager.openScreenRecordingSettings()
            } else {
                refocusActiveOverlay()
            }
            return
        }

        toolbarVM.isRecordingBarVisible = true
        RecordingSessionController.shared.prepareEmbeddedSession(with: targetRect)
        syncVideoOverlayPassThrough()
        updateToolbarVisibilityAndPosition()
        refreshAllCanvases()
        GeckoLogger.shared.log("展开内嵌视频录制子工具栏 (不跳页，支持实时画板标注): rect=\(Int(targetRect.width))x\(Int(targetRect.height))", level: .normal, category: "Record")
    }

    private func collapseEmbeddedRecordingBar() {
        guard isSnipping else { return }
        toolbarVM.isRecordingBarVisible = false
        syncVideoOverlayPassThrough()
        NSApp.activate(ignoringOtherApps: true)
        refocusActiveOverlay()
        updateToolbarVisibilityAndPosition()
        refreshAllCanvases()
    }

    /// Dynamically switches `SnipOverlayWindow.ignoresMouseEvents`:
    /// - During active recording when NO drawing tool is selected -> `ignoresMouseEvents = true` so the user
    ///   can click, scroll, and operate live app windows underneath!
    /// - Whenever ANY drawing tool (Rectangle, Arrow, Pencil, Marker, Text, Eraser) IS selected -> `ignoresMouseEvents = false`
    ///   so the user draws/edits annotations directly on the live recording!
    private func syncVideoOverlayPassThrough() {
        let recState = RecordingSessionController.shared.hudVM.state
        let activelyRecording = (recState == .recording || recState == .paused)
        let videoPassThrough = toolbarVM.isRecordingBarVisible && activelyRecording && (toolbarVM.activeTool == nil) && !isEditingText
        let longShotPassThrough = toolbarVM.isLongShotBarVisible
        let passThrough = videoPassThrough || longShotPassThrough

        for win in overlays {
            if win.ignoresMouseEvents != passThrough {
                win.ignoresMouseEvents = passThrough
            }
        }

        if passThrough {
            HotkeyManager.shared.registerTransientEscape { [weak self] in
                self?.handleProgressiveEscape()
            }
        } else {
            HotkeyManager.shared.unregisterTransientEscape()
        }

        if longShotPassThrough {
            HotkeyManager.shared.registerTransientLongShotKeys(
                onAutoScroll: { LongScreenshotController.shared.toggleAutoScroll() },
                onFinishEnter: { [weak self] in self?.performAction(.copyToClipboard, exitAfter: true) },
                onTrimStart: { LongScreenshotController.shared.vm.nudgeTrimStart(delta: 0.025) },
                onTrimEnd: { LongScreenshotController.shared.vm.nudgeTrimEnd(delta: -0.025) }
            )
        } else {
            HotkeyManager.shared.unregisterTransientLongShotKeys()
        }
    }

    public func handleProgressiveEscape() {
        guard isSnipping else { return }
        if isEditingText {
            commitAllInlineText()
            syncVideoOverlayPassThrough()
            return
        }
        if toolbarVM.isLongShotBarVisible {
            if LongScreenshotController.shared.vm.isAutoScrolling {
                LongScreenshotController.shared.stopAutoScroll()
                return
            }
            LongScreenshotController.shared.stopSession()
            collapseEmbeddedLongShotBar()
            return
        }
        if toolbarVM.isRecordingBarVisible {
            if toolbarVM.activeTool != nil && RecordingSessionController.shared.isActivelyCapturing {
                toolbarVM.clearActiveDrawingTool()
                return
            }
            RecordingSessionController.shared.cancelSession(notifyCollapse: false)
            collapseEmbeddedRecordingBar()
            return
        }
        requestCancelSnip()
    }

    public func refocusActiveOverlay() {
        guard isSnipping else { return }
        if let activeWin = overlays.first(where: { $0.snapshot.screenFrame.contains(cursorGlobalPoint) }) ?? overlays.first {
            activeWin.makeKeyAndOrderFront(nil)
            activeWin.makeFirstResponder(activeWin.contentView)
        }
    }

    private func refreshAllCanvases() {
        for cv in canvasViews {
            cv.needsDisplay = true
        }
    }

    private func presentPermissionErrorAlert(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = tr("需要屏幕录制权限", "Screen Recording Permission Needed")
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: tr("打开系统设置", "Open System Settings"))
        alert.addButton(withTitle: tr("取消", "Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            PermissionsManager.openScreenRecordingSettings()
        }
    }
}
