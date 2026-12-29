import AppKit
import CoreGraphics
import Foundation
import ImageIO

@MainActor
public final class PinManager {
    public static let shared = PinManager()

    public let totalGroups: Int = 5
    public private(set) var currentGroupIndex: Int = 0
    public private(set) var arePinsHidden: Bool = false
    public private(set) var isTemporarilyHiddenForSnip: Bool = false
    public private(set) var activePins: [PinPanel] = []
    public private(set) var closedRecoverablePins: [PinPanel] = []

    public var onOCRRequested: ((CGImage, NSRect) -> Void)?
    public var onPinsChanged: (() -> Void)?

    private let prefs = AppPreferences.shared
    private static let backupIOQueue = DispatchQueue(label: "com.gecko.pin.backup.io", qos: .utility)
    private var coalescedBackupTask: Task<Void, Never>?

    private var backupDirectoryURL: URL {
        let dir = GeckoLogger.shared.baseDirectoryURL.appendingPathComponent("pin_backups", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private init() {}

    public var currentGroupPins: [PinPanel] {
        activePins.filter { $0.groupIndex == currentGroupIndex }
    }

    /// Window IDs (`CGWindowID`) of currently visible floating `PinPanel`s in the active group,
    /// used so screenshots include on-screen Pins by default when `hidePinsDuringSnip == false`.
    public var visibleCurrentGroupPinWindowIDs: Set<CGWindowID> {
        guard !arePinsHidden && !isTemporarilyHiddenForSnip else { return [] }
        var ids = Set<CGWindowID>()
        for pin in currentGroupPins where pin.isVisible && pin.windowNumber > 0 {
            ids.insert(CGWindowID(pin.windowNumber))
        }
        return ids
    }

    /// Temporarily hides or restores current-group Pins during an active snip session when `hidePinsDuringSnip == true`,
    /// without altering the user's manual `arePinsHidden` (`⇧F3`) toggle state.
    public func setTemporarilyHiddenForSnip(_ hidden: Bool) {
        if hidden {
            guard !isTemporarilyHiddenForSnip else { return }
            isTemporarilyHiddenForSnip = true
            guard !arePinsHidden else { return }
            for pin in currentGroupPins {
                pin.hideAttachedWindows()
                pin.orderOut(nil)
            }
        } else {
            guard isTemporarilyHiddenForSnip else { return }
            isTemporarilyHiddenForSnip = false
            guard !arePinsHidden else { return }
            for pin in currentGroupPins {
                pin.orderFrontRegardless()
            }
        }
    }

    // MARK: - Pin Creation (From Snip, From Text, From Clipboard F3)

    @discardableResult
    public func pinImage(
        _ cgImage: CGImage,
        at globalRect: NSRect?,
        sourceText: String? = nil,
        group: Int? = nil,
        skipFlash: Bool = false
    ) -> PinPanel {
        let cfg = prefs.config
        let targetGroup = group ?? currentGroupIndex

        let logicalSize: NSSize
        let origin: NSPoint
        if let rect = globalRect {
            logicalSize = rect.size
            if cfg.pinUseSnipPosition {
                origin = rect.origin
            } else {
                let sFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
                origin = NSPoint(x: round(sFrame.midX - logicalSize.width * 0.5), y: round(sFrame.midY - logicalSize.height * 0.5))
            }
        } else {
            let scale = NSScreen.main?.backingScaleFactor ?? 2.0
            logicalSize = NSSize(
                width: max(24, round(CGFloat(cgImage.width) / scale)),
                height: max(24, round(CGFloat(cgImage.height) / scale))
            )
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
            let vFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            origin = NSPoint(
                x: max(vFrame.minX + 12, min(vFrame.maxX - logicalSize.width - 12, round(mouse.x - logicalSize.width * 0.5))),
                y: max(vFrame.minY + 12, min(vFrame.maxY - logicalSize.height - 12, round(mouse.y - logicalSize.height * 0.5)))
            )
        }

        let panel = PinPanel(
            groupIndex: targetGroup,
            cgImage: cgImage,
            logicalSize: logicalSize,
            initialOrigin: origin,
            sourceText: sourceText,
            prefs: prefs
        )
        wirePanelCallbacks(panel)
        activePins.append(panel)

        if targetGroup == currentGroupIndex {
            arePinsHidden = false
            if cfg.activateOnNewPin {
                panel.makeKeyAndOrderFront(nil)
            } else {
                panel.orderFrontRegardless()
            }
            if cfg.flashOnNewPin && !skipFlash {
                panel.flashBorder()
            }
        }

        saveBackupIfEnabled()
        GeckoLogger.shared.log(
            "新建悬浮贴图: id=\(panel.pinID.uuidString.prefix(8)), group=\(targetGroup + 1), size=\(Int(logicalSize.width))x\(Int(logicalSize.height)), activeTotal=\(activePins.count)",
            level: .normal,
            category: "Pin"
        )
        onPinsChanged?()
        return panel
    }

    public func pinText(_ text: String, html: NSAttributedString? = nil) -> Bool {
        guard prefs.config.enableTextToImagePin else { return false }
        guard let rendered = TextToImageRenderer.render(text: text, attributedHTML: html, prefs: prefs) else {
            return false
        }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        let vFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: max(vFrame.minX + 12, min(vFrame.maxX - rendered.logicalSize.width - 12, round(mouse.x - rendered.logicalSize.width * 0.5))),
            y: max(vFrame.minY + 12, min(vFrame.maxY - rendered.logicalSize.height - 12, round(mouse.y - rendered.logicalSize.height * 0.5)))
        )
        _ = pinImage(
            rendered.cgImage,
            at: NSRect(origin: origin, size: rendered.logicalSize),
            sourceText: rendered.sourceText
        )
        return true
    }

    /// Invoked when global `F3` is pressed outside snipping!
    public func handlePasteFromClipboardHotkey() {
        let cfg = prefs.config
        // Check `在贴图闪烁时按下贴图键，隐藏所有贴图`
        if cfg.hideAllIfPinPressedDuringFlash && currentGroupPins.contains(where: \.isFlashing) {
            setAllPinsHidden(true)
            return
        }

        // If pins were hidden, unhide them if clipboard is empty
        let pb = NSPasteboard.general

        // 1. Image on clipboard?
        if let images = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
           let firstImg = images.first,
           let cgImg = firstImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let size = firstImg.size.width > 1 ? firstImg.size : NSSize(width: cgImg.width / 2, height: cgImg.height / 2)
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
            let vFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let origin = NSPoint(
                x: max(vFrame.minX + 12, min(vFrame.maxX - size.width - 12, round(mouse.x - size.width * 0.5))),
                y: max(vFrame.minY + 12, min(vFrame.maxY - size.height - 12, round(mouse.y - size.height * 0.5)))
            )
            _ = pinImage(cgImg, at: NSRect(origin: origin, size: size))
            return
        }

        // 2. Text / HTML / Color code on clipboard?
        if cfg.enableTextToImagePin, let str = pb.string(forType: .string), !str.isEmpty {
            var htmlAttr: NSAttributedString? = nil
            if !cfg.ignoreHTMLWhenConvertingText, let htmlData = pb.data(forType: .html) {
                htmlAttr = try? NSAttributedString(
                    data: htmlData,
                    options: [.documentType: NSAttributedString.DocumentType.html],
                    documentAttributes: nil
                )
            }
            if pinText(str, html: htmlAttr) {
                return
            }
        }

        // 3. Fallback: if pins are currently hidden, show them!
        if arePinsHidden {
            setAllPinsHidden(false)
        }
    }

    // MARK: - Group Switching (`⌘F3`), Visibility (`⇧F3`), Click-Through & Recovery

    public func toggleAllPinsVisibility() {
        setAllPinsHidden(!arePinsHidden)
    }

    public func setAllPinsHidden(_ hidden: Bool) {
        arePinsHidden = hidden
        for pin in currentGroupPins {
            if hidden {
                pin.hideAttachedWindows()
                pin.orderOut(nil)
            } else {
                pin.orderFrontRegardless()
            }
        }
        onPinsChanged?()
    }

    public func switchToPinGroup(_ targetGroup: Int) {
        let clamped = max(0, min(totalGroups - 1, targetGroup))
        for pin in currentGroupPins {
            pin.hideAttachedWindows()
            pin.orderOut(nil)
        }
        currentGroupIndex = clamped
        arePinsHidden = false
        for pin in currentGroupPins {
            pin.orderFrontRegardless()
            if prefs.config.flashOnGroupSwitch {
                pin.flashBorder()
            }
        }
        onPinsChanged?()
    }

    public func cycleNextPinGroup() {
        // Prefer next non-empty group if available, else increment mod totalGroups
        for offset in 1...totalGroups {
            let candidate = (currentGroupIndex + offset) % totalGroups
            if activePins.contains(where: { $0.groupIndex == candidate }) {
                switchToPinGroup(candidate)
                return
            }
        }
        switchToPinGroup((currentGroupIndex + 1) % totalGroups)
    }

    public func toggleGlobalClickThrough() {
        let mouse = NSEvent.mouseLocation
        if let hovered = currentGroupPins.reversed().first(where: { $0.frame.contains(mouse) }) {
            hovered.isClickThrough.toggle()
        } else {
            let anyClickThrough = currentGroupPins.contains(where: \.isClickThrough)
            for p in currentGroupPins {
                p.isClickThrough = !anyClickThrough
            }
        }
        onPinsChanged?()
    }

    public func restoreAllClickThroughPins() {
        for p in activePins {
            p.isClickThrough = false
        }
        onPinsChanged?()
    }

    @discardableResult
    public func restoreLastClosedPin() -> Bool {
        guard let panel = closedRecoverablePins.popLast() else { return false }
        panel.groupIndex = currentGroupIndex
        activePins.append(panel)
        arePinsHidden = false
        panel.makeKeyAndOrderFront(nil)
        panel.flashBorder()
        saveBackupIfEnabled()
        onPinsChanged?()
        return true
    }

    public func closePanel(_ panel: PinPanel, permanentDestroy: Bool) {
        panel.hideAttachedWindows()
        panel.orderOut(nil)
        activePins.removeAll { $0.pinID == panel.pinID }

        let maxRec = max(0, prefs.config.recoverablePinCount)
        if !permanentDestroy && maxRec > 0 {
            closedRecoverablePins.append(panel)
            if closedRecoverablePins.count > maxRec {
                let evicted = closedRecoverablePins.removeFirst()
                evicted.tearDownForPermanentClose()
            }
        } else {
            panel.tearDownForPermanentClose()
        }

        saveBackupIfEnabled()
        onPinsChanged?()
    }

    public func closeAllCurrentGroupPins(permanentDestroy: Bool) {
        let targets = currentGroupPins
        guard !targets.isEmpty else { return }

        let shouldConfirm = permanentDestroy
            ? prefs.config.confirmDestroyMultiplePins
            : prefs.config.confirmCloseMultiplePins

        if targets.count > 1 && shouldConfirm {
            let alert = NSAlert()
            alert.messageText = permanentDestroy
                ? tr("确定销毁当前组全部 \(targets.count) 张贴图？", "Destroy all \(targets.count) pinned images in this group?")
                : tr("确定关闭当前组全部 \(targets.count) 张贴图？", "Close all \(targets.count) pinned images in this group?")
            alert.informativeText = permanentDestroy
                ? tr("销毁后的贴图将无法恢复。", "Destroyed images cannot be restored.")
                : tr("关闭后可通过托盘菜单恢复最近关闭的贴图。", "Closed images can be restored from the tray menu.")
            alert.addButton(withTitle: permanentDestroy ? tr("全部销毁", "Destroy All") : tr("全部关闭", "Close All"))
            alert.addButton(withTitle: tr("取消", "Cancel"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() != .alertFirstButtonReturn {
                return
            }
        }

        for p in targets {
            closePanel(p, permanentDestroy: permanentDestroy)
        }
    }

    private func wirePanelCallbacks(_ panel: PinPanel) {
        panel.onRequestClose = { [weak self] p, permanent in
            self?.closePanel(p, permanentDestroy: permanent)
        }
        panel.onRequestOCR = { [weak self] cg, rect in
            self?.onOCRRequested?(cg, rect)
        }
        panel.onRequestMoveGroup = { [weak self] p, newGroup in
            guard let self = self else { return }
            p.groupIndex = newGroup
            if newGroup != self.currentGroupIndex {
                p.hideAttachedWindows()
                p.orderOut(nil)
            }
            self.saveBackupIfEnabled()
            self.onPinsChanged?()
        }
        panel.onStateMutated = { [weak self] in
            self?.saveBackupIfEnabled()
        }
    }

    // MARK: - Auto-Backup & Restore (`常规 -> 自动备份`)

    private struct PinBackupWriteSnapshot: Sendable {
        let metadata: PinBackupMetadata
        let cgImage: CGImage
    }

    /// Coalesces rapid-fire Pin mutations (60Hz scroll zoom, opacity wheel, rapid F3 spam) and performs
    /// PNG encoding + atomic `manifest.json` writes off the Main Thread!
    public func saveBackupIfEnabled() {
        guard prefs.config.autoBackup else { return }
        coalescedBackupTask?.cancel()
        coalescedBackupTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 160_000_000)
            guard !Task.isCancelled, let self = self else { return }
            self.enqueueBackupWriteNow()
        }
    }

    /// Synchronously flushes the current Pin backup snapshot (called on app quit and deterministic tests).
    public func flushBackupSynchronously() {
        coalescedBackupTask?.cancel()
        coalescedBackupTask = nil
        guard prefs.config.autoBackup else { return }
        let dir = backupDirectoryURL
        let snapshots = captureBackupSnapshots()
        Self.backupIOQueue.sync {
            Self.writeBackupSnapshots(snapshots, to: dir)
        }
    }

    private func enqueueBackupWriteNow() {
        guard prefs.config.autoBackup else { return }
        let dir = backupDirectoryURL
        let snapshots = captureBackupSnapshots()
        Self.backupIOQueue.async {
            Self.writeBackupSnapshots(snapshots, to: dir)
        }
    }

    private func captureBackupSnapshots() -> [PinBackupWriteSnapshot] {
        activePins.map { p in
            let imgName = "\(p.pinID.uuidString).png"
            let meta = PinBackupMetadata(
                id: p.pinID,
                groupIndex: p.groupIndex,
                frameX: p.frame.origin.x,
                frameY: p.frame.origin.y,
                baseWidth: p.baseLogicalSize.width,
                baseHeight: p.baseLogicalSize.height,
                zoomScale: p.zoomScale,
                opacity: p.pinOpacity,
                quarterTurnsCW: p.quarterTurnsCW,
                flipHorizontal: p.flipHorizontal,
                flipVertical: p.flipVertical,
                isThumbnail: p.isQuickThumbnail,
                sourceText: p.sourceText,
                imageFileName: imgName
            )
            return PinBackupWriteSnapshot(metadata: meta, cgImage: p.baseCGImage)
        }
    }

    nonisolated private static func writeBackupSnapshots(_ snapshots: [PinBackupWriteSnapshot], to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var manifest: [PinBackupMetadata] = []
        manifest.reserveCapacity(snapshots.count)
        var activeImageFiles = Set<String>()

        for item in snapshots {
            let imgName = item.metadata.imageFileName
            activeImageFiles.insert(imgName)
            let imgURL = dir.appendingPathComponent(imgName)
            if !FileManager.default.fileExists(atPath: imgURL.path) {
                if let png = OCRService.encodePNG(item.cgImage) {
                    try? png.write(to: imgURL, options: .atomic)
                }
            }
            manifest.append(item.metadata)
        }

        let manifestURL = dir.appendingPathComponent("manifest.json")
        if let data = try? JSONEncoder().encode(manifest) {
            try? data.write(to: manifestURL, options: .atomic)
        }

        if let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path) {
            for f in files where f.hasSuffix(".png") && !activeImageFiles.contains(f) {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
            }
        }
    }

    public func restoreFromBackupIfEnabled() {
        guard prefs.config.autoBackup else { return }
        let dir = backupDirectoryURL
        let manifestURL = dir.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let items = try? JSONDecoder().decode([PinBackupMetadata].self, from: data) else {
            return
        }

        for meta in items {
            let imgURL = dir.appendingPathComponent(meta.imageFileName)
            guard let src = CGImageSourceCreateWithURL(imgURL as CFURL, nil),
                  let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                continue
            }
            let panel = PinPanel(
                pinID: meta.id,
                groupIndex: meta.groupIndex,
                cgImage: cg,
                logicalSize: NSSize(width: meta.baseWidth, height: meta.baseHeight),
                initialOrigin: NSPoint(x: meta.frameX, y: meta.frameY),
                sourceText: meta.sourceText,
                prefs: prefs
            )
            panel.zoomScale = CGFloat(meta.zoomScale)
            panel.pinOpacity = CGFloat(meta.opacity)
            panel.alphaValue = panel.pinOpacity
            panel.quarterTurnsCW = meta.quarterTurnsCW
            panel.flipHorizontal = meta.flipHorizontal
            panel.flipVertical = meta.flipVertical
            panel.isQuickThumbnail = meta.isThumbnail
            panel.setFrame(NSRect(origin: NSPoint(x: meta.frameX, y: meta.frameY), size: panel.targetWindowSize), display: true)
            wirePanelCallbacks(panel)
            activePins.append(panel)
            if meta.groupIndex == currentGroupIndex {
                panel.orderFrontRegardless()
            }
        }
        if !activePins.isEmpty {
            onPinsChanged?()
        }
    }
}
