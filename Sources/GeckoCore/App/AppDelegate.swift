import AppKit
import Carbon
import Foundation
import SwiftUI

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private var helpWindow: NSWindow?
    private let prefs = AppPreferences.shared
    private let hotkeys = HotkeyManager.shared
    private let snipController = SnipSessionController.shared
    private let recordingController = RecordingSessionController.shared
    private let pinManager = PinManager.shared
    private let ocrWindow = OCRResultWindowController.shared

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        if AppRelocator.relocateToApplicationsIfNeeded() {
            return
        }
        NSApp.setActivationPolicy(.accessory)
        GeckoLogger.shared.log("Gecko launched from \(Bundle.main.bundleURL.path)")

        setupStandardMainMenu()
        setupStatusBarItem()
        setupWiring()
        hotkeys.registerAll(from: prefs)
        pinManager.restoreFromBackupIfEnabled()
    }

    /// Installs a standard AppKit main menu (App + Edit + Window) so all `TextField`, `SecureField`,
    /// `TextEditor`, and `NSTextView` controls support `⌘A` (Select All), `⌘C`, `⌘V`, `⌘X`, `⌘Z`, and `⇧⌘Z`
    /// even while running as a menu-bar `.accessory` application.
    public func setupStandardMainMenu() {
        let mainMenu = NSMenu()

        // 1. Application Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Gecko")
        let prefItem = NSMenuItem(title: tr("首选项...", "Preferences..."), action: #selector(menuOpenPreferences), keyEquivalent: ",")
        prefItem.target = self
        appMenu.addItem(prefItem)
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(title: tr("退出 Gecko", "Quit Gecko"), action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // 2. Standard Edit Menu (routes ⌘A / ⌘C / ⌘V / ⌘X / ⌘Z / ⇧⌘Z through AppKit's First Responder chain!)
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: tr("编辑", "Edit"))

        let undoItem = NSMenuItem(title: tr("撤销", "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(undoItem)

        let redoItem = NSMenuItem(title: tr("重做", "Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)

        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: tr("剪切", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: tr("复制", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: tr("粘贴", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: tr("全选", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))

        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // 3. Window Menu (`⌘W` close key window)
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: tr("窗口", "Window"))
        windowMenu.addItem(NSMenuItem(title: tr("关闭窗口", "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    public func applicationWillTerminate(_ notification: Notification) {
        pinManager.flushBackupSynchronously()
        hotkeys.unregisterAll()
    }

    // MARK: - Tray Icon & Menu (1:1 Aligned with Uploaded Screenshot)

    private func setupStatusBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = Self.makeSnipasteStyleTemplateIcon()
            updateStatusItemTooltip()
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    private func updateStatusItemTooltip() {
        statusItem?.button?.toolTip = tr(
            "Gecko — 截屏 (\(prefs.config.snipHotkey.displayString)) / 贴图 (\(prefs.config.pinHotkey.displayString))",
            "Gecko — Snip (\(prefs.config.snipHotkey.displayString)) / Paste (\(prefs.config.pinHotkey.displayString))"
        )
    }

    /// Draws the monochrome macOS menu bar template icon (`18x18 pt`) using the exact geometry
    /// of `Resources/icon.svg` (including the lifted top-right block + 22% original-slot ghost!).
    public static func makeSnipasteStyleTemplateIcon() -> NSImage {
        let canvasSize: CGFloat = 18.0
        let img = NSImage(size: NSSize(width: canvasSize, height: canvasSize), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }

            // Exact bounding box of Resources/icon.svg: X in [53.9, 204.4], Y in [33.7, 222.9]
            // Fit height (189.2) cleanly to 15.0pt centered inside 18x18pt (Apple HIG menu bar glyph height).
            let svgMinX: CGFloat = 53.9
            let svgMaxX: CGFloat = 204.4
            let svgMinY: CGFloat = 33.7
            let svgMaxY: CGFloat = 222.9
            let svgW = svgMaxX - svgMinX // 150.5
            let svgH = svgMaxY - svgMinY // 189.2

            let targetH: CGFloat = 15.0
            let scale = targetH / svgH
            let targetW = svgW * scale
            let offsetX = (canvasSize - targetW) * 0.5
            let offsetY = (canvasSize - targetH) * 0.5

            func fillPoly(_ pts: [(CGFloat, CGFloat)], alpha: CGFloat) {
                guard let first = pts.first else { return }
                let path = CGMutablePath()
                path.move(to: CGPoint(
                    x: offsetX + (first.0 - svgMinX) * scale,
                    y: offsetY + (first.1 - svgMinY) * scale
                ))
                for p in pts.dropFirst() {
                    path.addLine(to: CGPoint(
                        x: offsetX + (p.0 - svgMinX) * scale,
                        y: offsetY + (p.1 - svgMinY) * scale
                    ))
                }
                path.closeSubpath()
                ctx.setFillColor(NSColor.black.withAlphaComponent(alpha).cgColor)
                ctx.addPath(path)
                ctx.fillPath()
            }

            // 1. 左上方块
            fillPoly([(53.9, 47.5), (114.1, 47.5), (114.1, 113.7), (53.9, 113.7)], alpha: 1.0)
            // 2. 左下切角块
            fillPoly([(53.9, 124.9), (114.1, 124.9), (114.1, 162.7), (53.9, 222.9)], alpha: 1.0)
            // 3. 右下切角块
            fillPoly([(126.1, 124.9), (186.3, 124.9), (186.3, 222.9), (126.1, 162.7)], alpha: 1.0)
            // 4. 右上原位残影 (22% alpha)
            fillPoly([(126.1, 47.5), (186.3, 47.5), (186.3, 113.7), (126.1, 113.7)], alpha: 0.22)
            // 5. 悬浮阴影 (16% alpha)
            fillPoly([(144.2, 38.9), (204.4, 38.9), (204.4, 105.1), (144.2, 105.1)], alpha: 0.16)
            // 6. 右上抬起的方块 (100% alpha)
            fillPoly([(139.9, 33.7), (200.1, 33.7), (200.1, 100.0), (139.9, 100.0)], alpha: 1.0)

            return true
        }
        img.isTemplate = true
        return img
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildTrayMenu(menu)
    }

    public func rebuildTrayMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let cfg = prefs.config

        // If a screen recording is currently running, show a prominent top item to finish/stop it!
        if recordingController.isSessionOpen {
            let stopRecItem = NSMenuItem(
                title: recordingController.isActivelyCapturing
                    ? tr("■ 完成当前录屏并预览", "■ Finish Recording & Preview")
                    : tr("关闭录屏选区框", "Close Recording Frame"),
                action: #selector(menuStopOrCloseRecording),
                keyEquivalent: ""
            )
            stopRecItem.target = self
            menu.addItem(stopRecItem)
            menu.addItem(.separator())
        }

        // 1. 截屏 / Snip
        let snipItem = NSMenuItem(title: tr("截屏", "Snip"), action: #selector(menuStartSnip), keyEquivalent: "")
        snipItem.target = self
        applyMenuKeyEquivalent(to: snipItem, from: cfg.snipHotkey)
        menu.addItem(snipItem)

        if cfg.enhancedTrayMenu {
            // 1.1 截屏并自动复制 / Snip and copy
            let autoCopyItem = NSMenuItem(title: tr("截屏并自动复制", "Snip and copy"), action: #selector(menuSnipAndCopy), keyEquivalent: "")
            autoCopyItem.target = self
            applyMenuKeyEquivalent(to: autoCopyItem, from: cfg.snipAndCopyHotkey)
            menu.addItem(autoCopyItem)

            // 1.2 自定义截屏 / Custom snip (1:1 Snipaste Enhanced Tray Menu label)
            let customItem = NSMenuItem(title: tr("自定义截屏", "Custom snip"), action: #selector(menuCustomSnip), keyEquivalent: "")
            customItem.target = self
            applyMenuKeyEquivalent(to: customItem, from: cfg.customSnipHotkey)
            menu.addItem(customItem)
        }

        // 2. 贴图 / Paste
        let pasteItem = NSMenuItem(title: tr("贴图", "Paste"), action: #selector(menuPasteClipboard), keyEquivalent: "")
        pasteItem.target = self
        applyMenuKeyEquivalent(to: pasteItem, from: cfg.pinHotkey)
        menu.addItem(pasteItem)

        if cfg.enhancedTrayMenu {
            // 2.1 隐藏/显示所有贴图 / Hide/Show all images (1:1 Snipaste Enhanced Tray Menu!)
            let topToggleAllItem = NSMenuItem(
                title: tr("隐藏/显示所有贴图", "Hide/Show all images"),
                action: #selector(menuToggleAllPins),
                keyEquivalent: ""
            )
            topToggleAllItem.target = self
            applyMenuKeyEquivalent(to: topToggleAllItem, from: cfg.togglePinsHotkey)
            menu.addItem(topToggleAllItem)

            // 2.2 切换到另一贴图组 / Switch to another image group (1:1 Snipaste Enhanced Tray Menu!)
            let topSwitchGrpItem = NSMenuItem(
                title: tr("切换到另一贴图组", "Switch to another image group"),
                action: #selector(menuCyclePinGroup),
                keyEquivalent: ""
            )
            topSwitchGrpItem.target = self
            applyMenuKeyEquivalent(to: topSwitchGrpItem, from: cfg.switchPinGroupHotkey)
            menu.addItem(topSwitchGrpItem)
        }

        // 3. 清空截屏历史 / Clear snip history
        let clearHistItem = NSMenuItem(title: tr("清空截屏历史", "Clear snip history"), action: #selector(menuClearHistory), keyEquivalent: "")
        clearHistItem.target = self
        clearHistItem.isEnabled = !SnipHistoryStore.shared.records.isEmpty || !SnipHistoryStore.shared.regions.isEmpty
        menu.addItem(clearHistItem)

        menu.addItem(.separator())

        // 4. 禁用快捷键 / Disable shortcuts
        let disableHKItem = NSMenuItem(title: tr("禁用快捷键", "Disable shortcuts"), action: #selector(menuToggleDisableHotkeys), keyEquivalent: "")
        disableHKItem.target = self
        disableHKItem.state = hotkeys.areHotkeysDisabled ? .on : .off
        menu.addItem(disableHKItem)

        menu.addItem(.separator())

        // 5. 贴图 > Submenu / Pin > Submenu
        let pinSubTitle = tr("贴图", "Pin")
        let pinSubmenu = NSMenu(title: pinSubTitle)

        let toggleAllItem = NSMenuItem(
            title: pinManager.arePinsHidden
                ? tr("显示所有贴图", "Show all images")
                : tr("隐藏/显示所有贴图", "Hide/Show all images"),
            action: #selector(menuToggleAllPins),
            keyEquivalent: ""
        )
        toggleAllItem.target = self
        applyMenuKeyEquivalent(to: toggleAllItem, from: cfg.togglePinsHotkey)
        pinSubmenu.addItem(toggleAllItem)

        let switchGrpItem = NSMenuItem(title: tr("切换到另一贴图组", "Switch to another image group"), action: #selector(menuCyclePinGroup), keyEquivalent: "")
        switchGrpItem.target = self
        applyMenuKeyEquivalent(to: switchGrpItem, from: cfg.switchPinGroupHotkey)
        pinSubmenu.addItem(switchGrpItem)

        pinSubmenu.addItem(.separator())
        for g in 0..<pinManager.totalGroups {
            let count = pinManager.activePins.filter { $0.groupIndex == g }.count
            let gTitle = tr("贴图组 \(g + 1) (\(count))", "Group \(g + 1) (\(count))")
            let gItem = NSMenuItem(title: gTitle, action: #selector(menuSelectPinGroup(_:)), keyEquivalent: "")
            gItem.target = self
            gItem.tag = g
            if pinManager.currentGroupIndex == g { gItem.state = .on }
            pinSubmenu.addItem(gItem)
        }

        pinSubmenu.addItem(.separator())
        let restoreClosedItem = NSMenuItem(
            title: tr(
                "恢复最近关闭的贴图 (\(pinManager.closedRecoverablePins.count))",
                "Restore closed image (\(pinManager.closedRecoverablePins.count))"
            ),
            action: #selector(menuRestoreClosedPin),
            keyEquivalent: ""
        )
        restoreClosedItem.target = self
        restoreClosedItem.isEnabled = !pinManager.closedRecoverablePins.isEmpty
        pinSubmenu.addItem(restoreClosedItem)

        let anyClickThrough = pinManager.activePins.contains(where: \.isClickThrough)
        let restoreCTItem = NSMenuItem(title: tr("取消所有鼠标穿透", "Cancel all click-through"), action: #selector(menuRestoreClickThrough), keyEquivalent: "")
        restoreCTItem.target = self
        restoreCTItem.isEnabled = anyClickThrough
        pinSubmenu.addItem(restoreCTItem)

        pinSubmenu.addItem(.separator())
        let closeAllItem = NSMenuItem(title: tr("关闭当前组所有贴图", "Close all images in group"), action: #selector(menuCloseGroupPins), keyEquivalent: "")
        closeAllItem.target = self
        closeAllItem.isEnabled = !pinManager.currentGroupPins.isEmpty
        pinSubmenu.addItem(closeAllItem)

        let destroyAllItem = NSMenuItem(title: tr("销毁当前组所有贴图", "Destroy all images in group"), action: #selector(menuDestroyGroupPins), keyEquivalent: "")
        destroyAllItem.target = self
        destroyAllItem.isEnabled = !pinManager.currentGroupPins.isEmpty
        pinSubmenu.addItem(destroyAllItem)

        let pinSubRoot = NSMenuItem(title: pinSubTitle, action: nil, keyEquivalent: "")
        pinSubRoot.submenu = pinSubmenu
        menu.addItem(pinSubRoot)

        menu.addItem(.separator())

        // 6. 首选项... (⌘,)
        let prefItem = NSMenuItem(title: tr("首选项...", "Preferences..."), action: #selector(menuOpenPreferences), keyEquivalent: ",")
        prefItem.keyEquivalentModifierMask = [.command]
        prefItem.target = self
        menu.addItem(prefItem)

        // 7. 帮助 / Help
        let helpItem = NSMenuItem(title: tr("帮助", "Help"), action: #selector(menuOpenHelp), keyEquivalent: "")
        helpItem.target = self
        menu.addItem(helpItem)

        menu.addItem(.separator())

        // 8. 退出 / Quit (⌘Q)
        let quitItem = NSMenuItem(title: tr("退出", "Quit"), action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func applyMenuKeyEquivalent(to item: NSMenuItem, from binding: HotkeyBinding) {
        guard binding.isEnabled else { return }
        var mask: NSEvent.ModifierFlags = []
        if (binding.carbonModifiers & UInt32(controlKey)) != 0 { mask.insert(.control) }
        if (binding.carbonModifiers & UInt32(optionKey)) != 0 { mask.insert(.option) }
        if (binding.carbonModifiers & UInt32(shiftKey)) != 0 { mask.insert(.shift) }
        if (binding.carbonModifiers & UInt32(cmdKey)) != 0 { mask.insert(.command) }

        if let scalar = Self.menuKeyScalar(for: binding.keyCode) {
            item.keyEquivalent = String(scalar)
            item.keyEquivalentModifierMask = mask
        }
    }

    private static func menuKeyScalar(for keyCode: UInt32) -> UnicodeScalar? {
        switch Int(keyCode) {
        case kVK_F1: return UnicodeScalar(NSF1FunctionKey)
        case kVK_F2: return UnicodeScalar(NSF2FunctionKey)
        case kVK_F3: return UnicodeScalar(NSF3FunctionKey)
        case kVK_F4: return UnicodeScalar(NSF4FunctionKey)
        case kVK_F5: return UnicodeScalar(NSF5FunctionKey)
        case kVK_F6: return UnicodeScalar(NSF6FunctionKey)
        case kVK_F7: return UnicodeScalar(NSF7FunctionKey)
        case kVK_F8: return UnicodeScalar(NSF8FunctionKey)
        case kVK_F9: return UnicodeScalar(NSF9FunctionKey)
        case kVK_F10: return UnicodeScalar(NSF10FunctionKey)
        case kVK_F11: return UnicodeScalar(NSF11FunctionKey)
        case kVK_F12: return UnicodeScalar(NSF12FunctionKey)
        default:
            let name = HotkeyBinding.keyCodeName(keyCode).lowercased()
            return name.count == 1 ? name.unicodeScalars.first : nil
        }
    }

    // MARK: - Wiring Between Modules

    private func setupWiring() {
        prefs.onHotkeysChanged = { [weak self] in
            guard let self = self else { return }
            self.hotkeys.registerAll(from: self.prefs)
            self.updateStatusItemTooltip()
        }

        NotificationCenter.default.addObserver(
            forName: .geckoLanguageDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateStatusItemTooltip()
                self?.helpWindow?.title = tr("Gecko 快捷键与使用帮助", "Gecko Shortcuts & Help")
            }
        }

        hotkeys.onAction = { [weak self] action in
            guard let self = self else { return }
            switch action {
            case .snip:
                self.snipController.startSnip(mode: .normal)
            case .snipAndCopy:
                self.snipController.startSnip(mode: .autoCopyOnSelect)
            case .customSnip:
                self.snipController.startSnip(mode: .customLastRegion)
            case .pin:
                if !self.snipController.pinCurrentSelectionIfSnipping() {
                    self.pinManager.handlePasteFromClipboardHotkey()
                }
            case .toggleAllPins:
                self.pinManager.toggleAllPinsVisibility()
            case .switchPinGroup:
                self.pinManager.cycleNextPinGroup()
            case .toggleClickThrough:
                self.pinManager.toggleGlobalClickThrough()
            }
        }

        snipController.onPinRequested = { [weak self] cgImage, rect in
            _ = self?.pinManager.pinImage(cgImage, at: rect)
        }

        snipController.onOCRRequested = { [weak self] cgImage, rect, duringSnip in
            self?.ocrWindow.present(for: cgImage, anchorRect: rect, duringSnip: duringSnip)
        }

        pinManager.onOCRRequested = { [weak self] cgImage, rect in
            self?.ocrWindow.present(for: cgImage, anchorRect: rect, duringSnip: false)
        }

        ocrWindow.onPinTextRequested = { [weak self] text in
            guard let self = self else { return }
            if self.snipController.isSnipping {
                self.snipController.endSnip()
            }
            _ = self.pinManager.pinText(text)
        }

        ocrWindow.onOpenOCRSettingsRequested = { [weak self] in
            if self?.snipController.isSnipping == true {
                self?.snipController.endSnip()
            }
            PreferencesWindowController.shared.show(tab: .ocr)
        }

        ocrWindow.onReturnFocusToSnip = { [weak self] in
            self?.snipController.refocusActiveOverlay()
        }
    }

    // MARK: - Menu Actions

    @objc private func menuStartSnip() { snipController.startSnip(mode: .normal) }
    @objc private func menuStopOrCloseRecording() {
        if recordingController.isActivelyCapturing {
            recordingController.stopAndPresentPreview()
        } else {
            recordingController.cancelSession(notifyCollapse: true)
        }
    }
    @objc private func menuSnipAndCopy() { snipController.startSnip(mode: .autoCopyOnSelect) }
    @objc private func menuCustomSnip() { snipController.startSnip(mode: .customLastRegion) }
    @objc private func menuPasteClipboard() { pinManager.handlePasteFromClipboardHotkey() }
    @objc private func menuClearHistory() { SnipHistoryStore.shared.clearAll() }
    @objc private func menuToggleDisableHotkeys() {
        hotkeys.setHotkeysDisabled(!hotkeys.areHotkeysDisabled, prefs: prefs)
    }
    @objc private func menuToggleAllPins() { pinManager.toggleAllPinsVisibility() }
    @objc private func menuCyclePinGroup() { pinManager.cycleNextPinGroup() }
    @objc private func menuSelectPinGroup(_ sender: NSMenuItem) { pinManager.switchToPinGroup(sender.tag) }
    @objc private func menuRestoreClosedPin() { _ = pinManager.restoreLastClosedPin() }
    @objc private func menuRestoreClickThrough() { pinManager.restoreAllClickThroughPins() }
    @objc private func menuCloseGroupPins() { pinManager.closeAllCurrentGroupPins(permanentDestroy: false) }
    @objc private func menuDestroyGroupPins() { pinManager.closeAllCurrentGroupPins(permanentDestroy: true) }
    @objc private func menuOpenPreferences() { PreferencesWindowController.shared.show() }
    @objc private func menuOpenHelp() {
        if helpWindow == nil {
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 540, height: 390),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            win.title = tr("Gecko 快捷键与使用帮助", "Gecko Shortcuts & Help")
            win.isReleasedWhenClosed = false
            win.delegate = self
            win.center()
            win.contentView = NSHostingView(rootView: InternalShortcutsReferenceView())
            helpWindow = win
        }
        helpWindow?.title = tr("Gecko 快捷键与使用帮助", "Gecko Shortcuts & Help")
        NSApp.activate(ignoringOtherApps: true)
        helpWindow?.makeKeyAndOrderFront(nil)
    }

    public func windowWillClose(_ notification: Notification) {
        if let closing = notification.object as? NSWindow, closing === helpWindow {
            helpWindow?.contentView = nil
            helpWindow = nil
        }
    }
    @objc private func menuQuit() { NSApp.terminate(nil) }
}
