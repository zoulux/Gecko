import AppKit
import SwiftUI
import UniformTypeIdentifiers

public enum PreferencesTopTab: String, CaseIterable {
    case general
    case interface
    case snip
    case pin
    case recording
    case output
    case control
    case ocr
    case about

    public var localizedTitle: String {
        switch self {
        case .general:   return tr("常规", "General")
        case .interface: return tr("界面", "UI")
        case .snip:      return tr("截屏", "Snip")
        case .pin:       return tr("贴图", "Pin")
        case .recording: return tr("录屏", "Record")
        case .output:    return tr("输出", "Output")
        case .control:   return tr("控制", "Control")
        case .ocr:       return tr("高级", "Advanced")
        case .about:     return tr("关于", "About")
        }
    }
}

@MainActor
public final class PreferencesNavigationState: ObservableObject {
    @Published public var selectedTab: PreferencesTopTab = .general
    public init(initialTab: PreferencesTopTab = .general) {
        self.selectedTab = initialTab
    }
}

/// Bridges macOS `NSFontPanel` to SwiftUI buttons for `界面字体` and `贴图 -> 转换 -> 字体`.
@MainActor
final class FontPickerCoordinator: NSObject, NSFontChanging {
    static let shared = FontPickerCoordinator()
    private var onPicked: ((String, Double) -> Void)?

    func present(fontName: String, fontSize: Double, onPicked: @escaping (String, Double) -> Void) {
        self.onPicked = onPicked
        let current = NSFont(name: fontName, size: CGFloat(fontSize)) ?? NSFont.systemFont(ofSize: CGFloat(fontSize))
        let fm = NSFontManager.shared
        fm.target = self
        fm.setSelectedFont(current, isMultiple: false)
        fm.orderFrontFontPanel(self)
    }

    func changeFont(_ sender: NSFontManager?) {
        guard let sender = sender else { return }
        let base = NSFont.systemFont(ofSize: 13)
        let converted = sender.convert(base)
        onPicked?(converted.familyName ?? converted.fontName, Double(converted.pointSize))
    }
}

struct PreferencesRootView: View {
    @ObservedObject var nav: PreferencesNavigationState
    @ObservedObject var prefs = AppPreferences.shared
    @ObservedObject var hotkeys = HotkeyManager.shared
    @ObservedObject var permissions = PermissionsMonitor.shared

    // Secondary sub-tab states matching all 13 Snipaste screenshots
    @State private var interfaceSubTab: Int = 0 // 0: 常规, 1: 放大镜
    @State private var snipSubTab: Int = 0      // 0: 显示, 1: 行为, 2: 按键
    @State private var pinSubTab: Int = 0       // 0: 显示, 1: 行为, 2: 转换
    @State private var controlSubTab: Int = 0   // 0: 全局快捷键, 1: 应用内快捷键, 2: 鼠标
    @State private var ocrSubTab: Int = 0       // 0: 文字识别 (OCR), 1: 文本翻译 (Translation)

    @State private var showNamingRulesPopover: Bool = false
    @State private var showInternalShortcutsSheet: Bool = false
    @State private var showAPIKeyPlaintext: Bool = false
    @State private var showTranslationAPIKeyPlaintext: Bool = false
    @State private var applePackZhEnStatus: AppleLanguagePackState = .needsDownload
    @State private var isInstallingApplePack: Bool = false
    @State private var llmTestStatus: String?
    @State private var isTestingLLM: Bool = false

    var body: some View {
        VStack(spacing: 12) {
            // Top 9-tab segmented bar (常规 | 界面 | 截屏 | 贴图 | 录屏 | 输出 | 控制 | OCR | 关于)
            Picker("", selection: $nav.selectedTab) {
                ForEach(PreferencesTopTab.allCases, id: \.self) { tab in
                    Text(tab.localizedTitle).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 18)
            .padding(.top, 12)

            // Tab container box
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    switch nav.selectedTab {
                    case .general:
                        generalTabView
                    case .interface:
                        interfaceTabView
                    case .snip:
                        snipTabView
                    case .pin:
                        pinTabView
                    case .recording:
                        recordingTabView
                    case .output:
                        outputTabView
                    case .control:
                        controlTabView
                    case .ocr:
                        ocrTabView
                    case .about:
                        aboutTabView
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
        .frame(width: 680, height: 555)
        .font(
            (prefs.config.uiFontName.isEmpty || prefs.config.uiFontName == "SF Pro")
                ? .system(size: CGFloat(max(11.0, min(16.0, prefs.config.uiFontSize))))
                : .custom(prefs.config.uiFontName, size: CGFloat(max(11.0, min(16.0, prefs.config.uiFontSize))))
        )
        .sheet(isPresented: $showInternalShortcutsSheet) {
            InternalShortcutsReferenceView()
        }
    }

    // MARK: - 1. 常规 Tab / General Tab

    private var generalTabView: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text(tr("显示语言:", "Language:"))
                    .frame(width: 96, alignment: .trailing)
                Picker("", selection: $prefs.config.displayLanguage) {
                    ForEach(AppDisplayLanguage.allCases, id: \.self) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }
                .labelsHidden()
                .frame(width: 180)
            }

            VStack(alignment: .leading, spacing: 9) {
                Toggle(tr("开机启动", "Launch at login"), isOn: Binding(
                    get: { prefs.config.launchAtLogin },
                    set: { prefs.setLaunchAtLogin($0) }
                ))
                Toggle(
                    tr("自动备份 (退出或重启时自动保存并恢复屏幕贴图)", "Auto backup (restore pinned images on relaunch)"),
                    isOn: $prefs.config.autoBackup
                )
                Toggle(tr("增强版托盘菜单", "Enhanced tray menu"), isOn: Binding(
                    get: { prefs.config.enhancedTrayMenu },
                    set: {
                        prefs.config.enhancedTrayMenu = $0
                        prefs.onTrayMenuStyleChanged?()
                    }
                ))
            }
            .padding(.leading, 26)

            HStack(spacing: 14) {
                Text(tr("扩展功能:", "Features:"))
                    .frame(width: 96, alignment: .trailing)
                Toggle(tr("长截图 (L)", "Long Screenshot (L)"), isOn: Binding(
                    get: { prefs.config.enableLongScreenshot },
                    set: { enabled in
                        prefs.config.enableLongScreenshot = enabled
                        if !enabled && LongScreenshotController.shared.isSessionActive {
                            LongScreenshotController.shared.stopSession()
                        }
                    }
                ))
                Toggle(tr("视频录制 (G)", "Video Recording (G)"), isOn: Binding(
                    get: { prefs.config.enableVideoRecording },
                    set: { enabled in
                        prefs.config.enableVideoRecording = enabled
                        if !enabled && RecordingSessionController.shared.isSessionOpen {
                            RecordingSessionController.shared.cancelSession(notifyCollapse: true)
                        }
                    }
                ))
                Toggle(tr("文字识别 (OCR)", "Text Recognition (OCR)"), isOn: Binding(
                    get: { prefs.config.enableOCR },
                    set: { enabled in
                        prefs.config.enableOCR = enabled
                        if !enabled {
                            OCRResultWindowController.shared.dismiss()
                        }
                    }
                ))
            }

            HStack(spacing: 12) {
                Text(tr("日志级别:", "Log level:"))
                    .frame(width: 96, alignment: .trailing)
                Picker("", selection: $prefs.config.logLevel) {
                    ForEach(GeckoLogLevel.allCases, id: \.self) { lv in
                        Text(lv.displayName).tag(lv)
                    }
                }
                .labelsHidden()
                .frame(width: 120)

                Button(tr("打开日志文件", "Open log file")) {
                    GeckoLogger.shared.openLogFile()
                }
            }

            GroupBox(tr("配置文件存储位置 (YAML 格式，含字段注释)", "Config file location (YAML format with comments)")) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text(tr("路径:", "Path:"))
                        TextField("", text: .constant(PathFormatter.abbreviateWithTilde(prefs.configFilePath)))
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                            .disabled(true)
                    }
                    HStack {
                        Button(tr("打开所在文件夹", "Open folder")) {
                            let dir = prefs.resolvedConfigURL.deletingLastPathComponent()
                            NSWorkspace.shared.open(dir)
                        }
                        Spacer()
                        Button(tr("打开", "Open")) {
                            prefs.persistToDisk()
                            NSWorkspace.shared.open(prefs.resolvedConfigURL)
                        }
                        Button(tr("更改", "Change")) {
                            chooseNewYAMLConfigPath()
                        }
                    }
                }
                .padding(8)
            }
            .padding(.top, 4)

            Spacer()
            restoreDefaultsFooter { prefs.resetGeneralDefaults() }
        }
    }

    // MARK: - 2. 界面 Tab / UI Tab

    private var interfaceTabView: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Spacer()
                Picker("", selection: $interfaceSubTab) {
                    Text(tr("常规", "General")).tag(0)
                    Text(tr("放大镜", "Magnifier")).tag(1)
                }
                .pickerStyle(.segmented)
                .frame(width: 210)
                Spacer()
            }

            if interfaceSubTab == 0 {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        Text(tr("界面字体:", "UI font:"))
                            .frame(width: 140, alignment: .trailing)
                        Button("\(prefs.config.uiFontName), \(Int(prefs.config.uiFontSize))") {
                            FontPickerCoordinator.shared.present(
                                fontName: prefs.config.uiFontName,
                                fontSize: prefs.config.uiFontSize
                            ) { name, size in
                                prefs.config.uiFontName = name
                                prefs.config.uiFontSize = size
                            }
                        }
                        .frame(minWidth: 140)
                    }

                    HStack(spacing: 12) {
                        Text(tr("主题颜色:", "Theme color:"))
                            .frame(width: 140, alignment: .trailing)
                        ColorPicker(tr("自定义", "Custom"), selection: hexColorBinding(\.themeColorHex), supportsOpacity: false)
                    }
                }
                .padding(.top, 20)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        Text(tr("颜色值:", "Color format:"))
                            .frame(width: 105, alignment: .trailing)
                        Text(prefs.config.colorFormat.rawValue)
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .frame(width: 44, alignment: .leading)
                        Button("-") { prefs.config.colorFormat.toggle() }
                            .frame(width: 36)
                        Button("+") { prefs.config.colorFormat.toggle() }
                            .frame(width: 36)
                    }

                    HStack(spacing: 18) {
                        Spacer().frame(width: 98)
                        Toggle(tr("隐藏 ‘#’", "Hide '#'"), isOn: $prefs.config.hideHexHash)
                        Toggle(tr("HEX 颜色值大写", "Uppercase HEX"), isOn: $prefs.config.hexUppercase)
                    }

                    HStack(spacing: 10) {
                        Text(tr("色彩空间:", "Color space:"))
                            .frame(width: 105, alignment: .trailing)
                        Picker("", selection: $prefs.config.magnifierColorSpace) {
                            ForEach(MagnifierColorSpaceOption.allCases, id: \.self) { opt in
                                Text(opt.displayName).tag(opt)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 190)
                    }

                    HStack(spacing: 10) {
                        Text(tr("显示:", "Show:"))
                            .frame(width: 105, alignment: .trailing)
                        Toggle(tr("操作提示", "Usage tips"), isOn: $prefs.config.magnifierShowTips)
                    }
                }
                .padding(.top, 12)
            }

            Spacer()
            restoreDefaultsFooter { prefs.resetInterfaceDefaults() }
        }
    }

    // MARK: - 3. 截屏 Tab / Snip Tab

    private var snipTabView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Spacer()
                Picker("", selection: $snipSubTab) {
                    Text(tr("显示", "Appearance")).tag(0)
                    Text(tr("行为", "Behavior")).tag(1)
                    Text(tr("按键", "Actions")).tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 280)
                Spacer()
            }

            if snipSubTab == 0 {
                VStack(alignment: .leading, spacing: 11) {
                    HStack(spacing: 10) {
                        Text(tr("边框宽度:", "Border width:"))
                        Stepper(value: $prefs.config.borderWidth, in: 1...12) {
                            Text(tr("\(prefs.config.borderWidth) 像素", "\(prefs.config.borderWidth) px"))
                                .font(.system(size: 13, design: .monospaced))
                        }
                    }

                    HStack(spacing: 14) {
                        Text(tr("遮罩颜色:", "Mask color:"))
                        ColorPicker("", selection: hexColorBinding(\.maskColorHex), supportsOpacity: false)
                            .labelsHidden()
                        Text(tr("遮罩不透明度:", "Mask opacity:"))
                        Slider(value: $prefs.config.maskOpacity, in: 0.0...0.90)
                            .frame(width: 140)
                        Text("\(Int(round(prefs.config.maskOpacity * 100)))%")
                            .font(.system(size: 12, design: .monospaced))
                    }

                    Toggle(tr("显示锚点 (选区 8 方向控制手柄)", "Show anchors (8 resize handles)"), isOn: $prefs.config.showAnchors)

                    HStack(spacing: 10) {
                        Text(tr("锚点描边颜色:", "Anchor border color:"))
                        ColorPicker("", selection: hexColorBinding(\.anchorBorderColorHex), supportsOpacity: false)
                            .labelsHidden()
                    }

                    HStack(spacing: 14) {
                        Text(tr("在放大镜中，显示:", "In magnifier, show:"))
                        Toggle(tr("遮罩", "Mask"), isOn: $prefs.config.magnifierShowMask)
                        Toggle(tr("边框", "Border"), isOn: $prefs.config.magnifierShowBorder)
                        Toggle(tr("锚点", "Anchors"), isOn: $prefs.config.magnifierShowAnchors)
                    }

                    Toggle(tr("显示全屏十字线", "Show fullscreen crosshair"), isOn: $prefs.config.showFullScreenCrosshair)
                    Toggle(tr("禁用辅助线", "Disable auxiliary lines"), isOn: $prefs.config.disableAuxiliaryLines)
                    Toggle(tr("显示快捷键提示", "Show shortcut hints"), isOn: $prefs.config.showShortcutHints)
                }
                .padding(.leading, 14)
            } else if snipSubTab == 1 {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 18) {
                        Toggle(tr("自动检测窗口", "Auto-detect windows"), isOn: $prefs.config.autoDetectWindows)
                        Toggle(tr("隐藏 1x1 提示", "Hide 1x1 size tip"), isOn: $prefs.config.hide1x1Hint)
                        Toggle(tr("启用长截图 (L)", "Enable Long Screenshot (L)"), isOn: $prefs.config.enableLongScreenshot)
                    }

                    HStack(spacing: 10) {
                        Toggle(tr("自动检测界面元素", "Auto-detect UI elements"), isOn: Binding(
                            get: { prefs.config.autoDetectUIElements },
                            set: { enabled in
                                prefs.config.autoDetectUIElements = enabled
                                if enabled && !PermissionsManager.hasAccessibilityPermission {
                                    PermissionsManager.requestAccessibilityPermission(prompt: true)
                                }
                            }
                        ))
                        if !PermissionsManager.hasAccessibilityPermission {
                            Button(tr("授权辅助功能", "Grant Accessibility")) {
                                PermissionsManager.openAccessibilitySettings()
                            }
                            .controlSize(.mini)
                        }
                    }

                    HStack(spacing: 18) {
                        Toggle(tr("捕捉鼠标指针", "Capture mouse cursor"), isOn: $prefs.config.captureCursor)
                        Toggle(tr("完全禁用指针显示", "Hide cursor completely"), isOn: $prefs.config.completelyDisableCursor)
                        Toggle(tr("截屏时隐藏贴图", "Hide pins while snipping"), isOn: $prefs.config.hidePinsDuringSnip)
                    }

                    HStack(spacing: 16) {
                        Stepper(value: $prefs.config.maxHistoryRegions, in: 1...30) {
                            Text(tr("最大历史截屏区域数: \(prefs.config.maxHistoryRegions)", "Max history regions: \(prefs.config.maxHistoryRegions)"))
                        }
                        Toggle(tr("循环", "Loop"), isOn: $prefs.config.loopHistoryRegions)
                    }

                    Stepper(value: $prefs.config.maxHistoryRecords, in: 0...50) {
                        Text(tr("最大历史记录数 (按 , / . 回溯): \(prefs.config.maxHistoryRecords)", "Max snip history records (replay via , / .): \(prefs.config.maxHistoryRecords)"))
                    }

                    GroupBox(tr("音效", "Sound Effect")) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text(tr("音效文件:", "Audio file:"))
                                TextField("", text: $prefs.config.soundFilePath)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 11.5, design: .monospaced))
                                Button {
                                    SoundPlayer.play(path: prefs.config.soundFilePath)
                                } label: {
                                    Image(systemName: "play.fill")
                                }
                                .help(tr("试听音效", "Preview sound"))
                            }
                            HStack(spacing: 16) {
                                Text(tr("何时:", "Play on:"))
                                Toggle(tr("复制到剪贴板", "Copy to clipboard"), isOn: $prefs.config.playSoundOnCopy)
                                Toggle(tr("快捷保存", "Quick save"), isOn: $prefs.config.playSoundOnQuickSave)
                                Spacer()
                                Button(tr("更改", "Change")) {
                                    chooseSoundFile()
                                }
                            }
                        }
                        .padding(6)
                    }
                }
                .padding(.leading, 10)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle(tr("禁用鼠标滚轮功能", "Disable mouse wheel during snipping"), isOn: $prefs.config.disableSnipScrollWheel)
                    Toggle(tr("按下 Esc 键时弹出确认对话框", "Ask for confirmation on Esc"), isOn: $prefs.config.confirmOnEscSnip)
                    Toggle(tr("忽略其他程序模拟的\"复制\"命令", "Ignore simulated Copy commands"), isOn: $prefs.config.ignoreSimulatedCopy)

                    GroupBox(tr("动作", "Actions")) {
                        VStack(alignment: .leading, spacing: 10) {
                            snipQuickActionRow(
                                title: tr("左键双击:", "Left double-click:"),
                                action: $prefs.config.snipDoubleClickAction,
                                exitAfter: $prefs.config.snipDoubleClickExit
                            )
                            snipQuickActionRow(
                                title: tr("中键单击:", "Middle click:"),
                                action: $prefs.config.snipMiddleClickAction,
                                exitAfter: $prefs.config.snipMiddleClickExit
                            )
                            snipQuickActionRow(
                                title: tr("回车键:", "Enter key:"),
                                action: $prefs.config.snipEnterKeyAction,
                                exitAfter: $prefs.config.snipEnterKeyExit
                            )
                        }
                        .padding(10)
                    }
                }
                .padding(.leading, 10)
            }

            Spacer()
            restoreDefaultsFooter { prefs.resetSnipDefaults() }
        }
    }

    private func snipQuickActionRow(
        title: String,
        action: Binding<SnipQuickActionType>,
        exitAfter: Binding<Bool>
    ) -> some View {
        let availableActions = SnipQuickActionType.allCases.filter {
            $0 != .ocr || prefs.config.enableOCR || action.wrappedValue == .ocr
        }
        return HStack(spacing: 10) {
            Text(title)
                .frame(width: 120, alignment: .trailing)
            Picker("", selection: action) {
                ForEach(availableActions, id: \.self) { t in
                    Text(t.displayName).tag(t)
                }
            }
            .labelsHidden()
            .frame(width: 175)

            Text(tr("然后", "then"))
            Toggle(tr("退出截屏", "quit snipping"), isOn: exitAfter)
        }
    }

    // MARK: - 4. 贴图 Tab / Pin Tab

    private var pinTabView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Spacer()
                Picker("", selection: $pinSubTab) {
                    Text(tr("显示", "Appearance")).tag(0)
                    Text(tr("行为", "Behavior")).tag(1)
                    Text(tr("转换", "Conversion")).tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 280)
                Spacer()
            }

            if pinSubTab == 0 {
                VStack(alignment: .leading, spacing: 14) {
                    Toggle(tr("窗口阴影", "Window shadow"), isOn: $prefs.config.pinWindowShadow)

                    Stepper(value: $prefs.config.pinDefaultOpacityPercent, in: 10...100, step: 5) {
                        Text(tr("默认不透明度:  \(prefs.config.pinDefaultOpacityPercent) %", "Default opacity:  \(prefs.config.pinDefaultOpacityPercent) %"))
                    }

                    Stepper(value: $prefs.config.pinMaxWindowSize, in: 1000...20000, step: 500) {
                        Text(tr("最大窗口尺寸:  \(prefs.config.pinMaxWindowSize)", "Max window size:  \(prefs.config.pinMaxWindowSize)"))
                    }

                    HStack(spacing: 10) {
                        Text(tr("快速缩略图大小:", "Thumbnail size:"))
                        Stepper(value: $prefs.config.pinThumbnailWidth, in: 24...300, step: 5) {
                            Text("\(prefs.config.pinThumbnailWidth)")
                                .frame(width: 36, alignment: .trailing)
                        }
                        Text("×")
                        Stepper(value: $prefs.config.pinThumbnailHeight, in: 24...300, step: 5) {
                            Text("\(prefs.config.pinThumbnailHeight)")
                                .frame(width: 36, alignment: .trailing)
                        }
                    }
                }
                .padding(.leading, 22)
                .padding(.top, 12)
            } else if pinSubTab == 1 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        Toggle(tr("使用截屏时的位置", "Use snipping position"), isOn: $prefs.config.pinUseSnipPosition)
                        Toggle(tr("鼠标滚轮缩放时以指针为中心", "Zoom around mouse cursor"), isOn: $prefs.config.pinZoomAtCursor)
                        Toggle(tr("平滑缩放", "Smooth scaling"), isOn: $prefs.config.pinSmoothScaling)
                        Toggle(tr("固定到所有虚拟桌面", "Show on all Desktops / Spaces"), isOn: $prefs.config.pinToAllSpaces)
                        Toggle(tr("截屏时隐藏贴图", "Hide pinned images while snipping"), isOn: $prefs.config.hidePinsDuringSnip)
                        Toggle(tr("缩略图接受\"重置\"操作", "Thumbnails accept Reset action"), isOn: $prefs.config.thumbnailAcceptsReset)
                        Toggle(tr("边框闪烁时使窗口半透明", "Make translucent when border flashes"), isOn: $prefs.config.translucentOnFlash)
                        Toggle(tr("切换到另一分组时自动闪烁贴图", "Flash images when switching groups"), isOn: $prefs.config.flashOnGroupSwitch)
                        Toggle(tr("在贴图闪烁时按下贴图键，隐藏所有贴图", "Pressing Paste while flashing hides all images"), isOn: $prefs.config.hideAllIfPinPressedDuringFlash)
                        Toggle(tr("拖放操作时保留原贴图", "Keep original image on drag & drop"), isOn: $prefs.config.keepOriginalOnDragDrop)
                        Toggle(tr("关闭多个贴图时弹出确认对话框", "Confirm before closing multiple images"), isOn: $prefs.config.confirmCloseMultiplePins)
                        Toggle(tr("销毁多个贴图时弹出确认对话框", "Confirm before destroying multiple images"), isOn: $prefs.config.confirmDestroyMultiplePins)

                        HStack(spacing: 14) {
                            Text(tr("新的图片被贴出时:", "When a new image is pinned:"))
                            Toggle(tr("闪烁", "Flash"), isOn: $prefs.config.flashOnNewPin)
                            Toggle(tr("激活", "Activate"), isOn: $prefs.config.activateOnNewPin)
                        }
                        .padding(.top, 3)

                        Stepper(value: $prefs.config.recoverablePinCount, in: 0...30) {
                            Text(tr("可被恢复的贴图数:  \(prefs.config.recoverablePinCount)", "Max recoverable closed images:  \(prefs.config.recoverablePinCount)"))
                        }
                        .padding(.top, 2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 14)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(tr("文字转图片", "Convert plain text to image"), isOn: $prefs.config.enableTextToImagePin)

                    GroupBox {
                        HStack(alignment: .center, spacing: 20) {
                            VStack(alignment: .leading, spacing: 10) {
                                Toggle(tr("总是忽略 HTML 格式", "Always ignore HTML formatting"), isOn: $prefs.config.ignoreHTMLWhenConvertingText)
                                Toggle(tr("不把文件路径转化成贴图", "Do not convert file paths to image"), isOn: $prefs.config.doNotConvertFilePathsToPin)

                                Stepper(value: $prefs.config.textPinPadding, in: 2...48, step: 2) {
                                    Text(tr("页边距:  \(prefs.config.textPinPadding) 像素", "Margin:  \(prefs.config.textPinPadding) px"))
                                }

                                Stepper(value: $prefs.config.textPinMaxWidth, in: 160...2400, step: 40) {
                                    Text(tr("图片最大宽度:  \(prefs.config.textPinMaxWidth) 像素", "Max image width:  \(prefs.config.textPinMaxWidth) px"))
                                }

                                HStack(spacing: 10) {
                                    Text(tr("字体:", "Font:"))
                                    Button("\(prefs.config.textPinFontName), \(Int(prefs.config.textPinFontSize))") {
                                        FontPickerCoordinator.shared.present(
                                            fontName: prefs.config.textPinFontName,
                                            fontSize: prefs.config.textPinFontSize
                                        ) { name, size in
                                            prefs.config.textPinFontName = name
                                            prefs.config.textPinFontSize = size
                                        }
                                    }
                                }

                                HStack(spacing: 14) {
                                    Text(tr("颜色:", "Colors:"))
                                    ColorPicker(tr("背景", "Background"), selection: hexColorBinding(\.textPinBackgroundHex), supportsOpacity: false)
                                    ColorPicker(tr("文本", "Text"), selection: hexColorBinding(\.textPinTextColorHex), supportsOpacity: false)
                                }
                            }

                            Spacer()

                            VStack(alignment: .leading, spacing: 2) {
                                Text(tr("预览", "Preview"))
                                Text("AaOo012")
                            }
                            .font(.custom(prefs.config.textPinFontName, size: CGFloat(prefs.config.textPinFontSize)))
                            .foregroundColor(Color(nsColor: NSColor.fromHex(prefs.config.textPinTextColorHex) ?? .black))
                            .padding(CGFloat(max(4, min(28, prefs.config.textPinPadding))))
                            .background(Color(nsColor: NSColor.fromHex(prefs.config.textPinBackgroundHex) ?? .white))
                            .overlay(Rectangle().stroke(Color.secondary.opacity(0.35), lineWidth: 1))
                            .padding(.trailing, 18)
                        }
                        .padding(10)
                    }
                    .disabled(!prefs.config.enableTextToImagePin)
                }
                .padding(.leading, 8)
            }

            Spacer()
            restoreDefaultsFooter { prefs.resetPinDefaults() }
        }
    }

    // MARK: - 4.5 录屏 Tab / Record Tab

    private var recordingTabView: some View {
        VStack(alignment: .leading, spacing: 9) {
            Toggle(
                tr("启用视频与 GIF 录制功能（关闭后将从截屏工具栏隐藏，且不响应快捷键 G）", "Enable Video & GIF Recording (hide from snip toolbar & disable G shortcut when off)"),
                isOn: Binding(
                    get: { prefs.config.enableVideoRecording },
                    set: { enabled in
                        prefs.config.enableVideoRecording = enabled
                        if !enabled && RecordingSessionController.shared.isSessionOpen {
                            RecordingSessionController.shared.cancelSession(notifyCollapse: true)
                        }
                    }
                )
            )
            .font(.system(size: 13, weight: .medium))

            GroupBox(tr("画面与声音采集默认值 (可在录屏悬浮控制条随时临时切换)", "Video & Audio Capture Defaults (toggleable anytime in HUD bar)")) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 18) {
                        HStack(spacing: 8) {
                            Text(tr("默认帧率:", "Default FPS:"))
                            Picker("", selection: $prefs.config.recordingDefaultFPS) {
                                Text("5 FPS").tag(5)
                                Text("15 FPS").tag(15)
                                Text(tr("24 FPS (推荐)", "24 FPS (Rec.)")).tag(24)
                                Text("30 FPS").tag(30)
                                Text("60 FPS").tag(60)
                            }
                            .labelsHidden()
                            .frame(width: 135)
                        }

                        HStack(spacing: 8) {
                            Text(tr("视频画质:", "Quality:"))
                            Picker("", selection: $prefs.config.recordingVideoQuality) {
                                ForEach(RecordingQualityOption.allCases, id: \.self) { q in
                                    Text(q.displayName).tag(q)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 165)
                        }
                    }

                    HStack(spacing: 8) {
                        Text(tr("开录倒计时:", "Countdown:"))
                        Picker("", selection: $prefs.config.recordingCountdownSeconds) {
                            Text(tr("无倒计时 (即点即录)", "No countdown (Instant)")).tag(0)
                            Text(tr("3 秒倒计时", "3 seconds")).tag(3)
                        }
                        .labelsHidden()
                        .frame(width: 185)
                    }

                    HStack(spacing: 22) {
                        Toggle(tr("显示鼠标指针", "Show mouse cursor"), isOn: $prefs.config.recordingShowCursor)
                        Toggle(tr("显示鼠标点击波纹高亮", "Highlight mouse clicks"), isOn: $prefs.config.recordingShowClickHighlight)
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Toggle(tr("默认开启系统内部声音 (仅 MP4)", "Capture system audio by default (MP4 only)"), isOn: $prefs.config.recordingCaptureSystemAudio)
                        Toggle(tr("默认开启麦克风录音 (仅 MP4，开启时才申请麦克风权限)", "Capture microphone by default (MP4 only, requests permission on demand)"), isOn: $prefs.config.recordingCaptureMicrophone)
                    }
                }
                .padding(6)
            }
            .disabled(!prefs.config.enableVideoRecording)
            .opacity(prefs.config.enableVideoRecording ? 1.0 : 0.55)

            GroupBox(tr("回放预览窗导出默认偏好", "Preview Window Export Defaults")) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 10) {
                        Text(tr("预览窗默认导出格式:", "Default export format:"))
                        Picker("", selection: $prefs.config.recordingDefaultExportFormat) {
                            ForEach(RecordingExportFormat.allCases, id: \.self) { fmt in
                                Text(fmt.displayName).tag(fmt)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 220)
                        .labelsHidden()
                    }

                    HStack(spacing: 18) {
                        HStack(spacing: 6) {
                            Text(tr("GIF 默认帧率:", "GIF FPS:"))
                            Picker("", selection: $prefs.config.recordingGIFDefaultFPS) {
                                Text("10 FPS").tag(10)
                                Text("15 FPS").tag(15)
                                Text("24 FPS").tag(24)
                            }
                            .labelsHidden()
                            .frame(width: 95)
                        }

                        HStack(spacing: 6) {
                            Text(tr("GIF 默认缩放:", "GIF scale:"))
                            Picker("", selection: $prefs.config.recordingGIFScalePercent) {
                                Text("100%").tag(100)
                                Text("75%").tag(75)
                                Text("50%").tag(50)
                            }
                            .labelsHidden()
                            .frame(width: 85)
                        }
                    }

                    Toggle(tr("GIF 默认叠加底部播放进度条", "Overlay bottom progress bar on GIF by default"), isOn: $prefs.config.recordingGIFShowProgressBar)
                }
                .padding(6)
            }
            .disabled(!prefs.config.enableVideoRecording)
            .opacity(prefs.config.enableVideoRecording ? 1.0 : 0.55)

            Text(tr("提示：在截屏选框工具栏点击「🎥 录屏」图标或按快捷键 G，即可将当前选区无缝转为实时录屏区域。", "Tip: Click the Video icon on the snip toolbar or press G to turn the current selection into a live recording region."))
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)

            Spacer()
            restoreDefaultsFooter { prefs.resetRecordingDefaults() }
        }
    }

    // MARK: - 5. 输出 Tab / Output Tab

    private var outputTabView: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Stepper(value: $prefs.config.outputImageQuality, in: -1...100) {
                    Text(tr("图像质量:  \(prefs.config.outputImageQuality)", "Image quality:  \(prefs.config.outputImageQuality)"))
                        .font(.system(size: 13, design: .monospaced))
                }
                Text(tr("(-1 表示无损默认，0~100 为 JPEG 压缩质量)", "(-1 = lossless default, 0~100 = JPEG quality)"))
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
            }

            GroupBox(tr("手动保存", "Manual Save")) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(tr("文件名:", "File name:")).frame(width: 68, alignment: .trailing)
                        TextField("", text: $prefs.config.manualSavePattern)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                    }
                    HStack(spacing: 8) {
                        Text(tr("预览:", "Preview:")).frame(width: 68, alignment: .trailing)
                        Text(OutputNaming.expandPattern(prefs.config.manualSavePattern))
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Toggle(tr("记住上一次使用的图片扩展名", "Remember last used image extension"), isOn: $prefs.config.rememberLastImageExtension)
                }
                .padding(6)
            }

            GroupBox(tr("快捷保存 (⇧⌘S)", "Quick Save (⇧⌘S)")) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(tr("显示通知", "Show notification"), isOn: $prefs.config.quickSaveShowNotification)
                    HStack(spacing: 8) {
                        Text(tr("路径:", "Path:")).frame(width: 56, alignment: .trailing)
                        TextField("", text: $prefs.config.quickSavePathPattern)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                    }
                    HStack(spacing: 8) {
                        Text(tr("预览:", "Preview:")).frame(width: 56, alignment: .trailing)
                        Text(PathFormatter.abbreviateWithTilde(OutputNaming.expandPattern(prefs.config.quickSavePathPattern)))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    HStack {
                        Spacer()
                        Button(tr("打开文件夹", "Open folder")) {
                            openParentDirectory(ofTemplate: prefs.config.quickSavePathPattern)
                        }
                        Button(tr("更改文件夹", "Change folder")) {
                            chooseOutputFolder(for: $prefs.config.quickSavePathPattern)
                        }
                    }
                }
                .padding(6)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(tr("自动保存 (每次完成截屏后自动保存副本)", "Auto save (automatically save a copy after each snip)"), isOn: $prefs.config.autoSaveEnabled)
                    HStack(spacing: 8) {
                        Text(tr("路径:", "Path:")).frame(width: 56, alignment: .trailing)
                        TextField("", text: $prefs.config.autoSavePathPattern)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11.5, design: .monospaced))
                            .disabled(!prefs.config.autoSaveEnabled)
                    }
                    HStack {
                        Text("\(tr("预览:", "Preview:")) \(PathFormatter.abbreviateWithTilde(OutputNaming.expandPattern(prefs.config.autoSavePathPattern)))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Button(tr("打开文件夹", "Open folder")) {
                            openParentDirectory(ofTemplate: prefs.config.autoSavePathPattern)
                        }
                        .disabled(!prefs.config.autoSaveEnabled)
                        Button(tr("更改文件夹", "Change folder")) {
                            chooseOutputFolder(for: $prefs.config.autoSavePathPattern)
                        }
                        .disabled(!prefs.config.autoSaveEnabled)
                    }
                }
                .padding(6)
            }

            Spacer()
            HStack {
                Button(tr("命名规则", "Naming rules")) {
                    showNamingRulesPopover.toggle()
                }
                .popover(isPresented: $showNamingRulesPopover) {
                    Text(OutputNaming.namingRulesDescription)
                        .font(.system(size: 12))
                        .padding(14)
                        .frame(width: 360)
                }
                Spacer()
                Button(tr("恢复默认", "Restore defaults")) {
                    prefs.resetOutputDefaults()
                }
            }
        }
    }

    // MARK: - 6. 控制 Tab / Control Tab

    private var controlTabView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Spacer()
                Picker("", selection: $controlSubTab) {
                    Text(tr("全局快捷键", "Global Shortcuts")).tag(0)
                    Text(tr("应用内快捷键", "In-App Shortcuts")).tag(1)
                    Text(tr("鼠标", "Mouse")).tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 360)
                Spacer()
            }

            if controlSubTab == 0 {
                VStack(alignment: .leading, spacing: 9) {
                    HotkeyRecorderRow(
                        label: tr("截屏:", "Snip:"),
                        binding: $prefs.config.snipHotkey,
                        isRegistered: hotkeys.registrationStatus[.snip] ?? false,
                        onChanged: { prefs.notifyHotkeysChanged() }
                    )
                    HotkeyRecorderRow(
                        label: tr("截屏并自动复制:", "Snip and copy:"),
                        binding: $prefs.config.snipAndCopyHotkey,
                        isRegistered: hotkeys.registrationStatus[.snipAndCopy] ?? false,
                        onChanged: { prefs.notifyHotkeysChanged() }
                    )
                    HotkeyRecorderRow(
                        label: tr("自定义截屏:", "Custom snip:"),
                        binding: $prefs.config.customSnipHotkey,
                        isRegistered: hotkeys.registrationStatus[.customSnip] ?? false,
                        onChanged: { prefs.notifyHotkeysChanged() }
                    )
                    HotkeyRecorderRow(
                        label: tr("贴图:", "Paste:"),
                        binding: $prefs.config.pinHotkey,
                        isRegistered: hotkeys.registrationStatus[.pin] ?? false,
                        onChanged: { prefs.notifyHotkeysChanged() }
                    )
                    HotkeyRecorderRow(
                        label: tr("隐藏/显示所有贴图:", "Hide/Show all images:"),
                        binding: $prefs.config.togglePinsHotkey,
                        isRegistered: hotkeys.registrationStatus[.toggleAllPins] ?? false,
                        onChanged: { prefs.notifyHotkeysChanged() }
                    )
                    HotkeyRecorderRow(
                        label: tr("切换到另一贴图组:", "Switch image group:"),
                        binding: $prefs.config.switchPinGroupHotkey,
                        isRegistered: hotkeys.registrationStatus[.switchPinGroup] ?? false,
                        onChanged: { prefs.notifyHotkeysChanged() }
                    )
                    HotkeyRecorderRow(
                        label: tr("开/关鼠标穿透:", "Toggle click-through:"),
                        binding: $prefs.config.toggleClickThroughHotkey,
                        isRegistered: hotkeys.registrationStatus[.toggleClickThrough] ?? false,
                        onChanged: { prefs.notifyHotkeysChanged() }
                    )
                }
                .padding(.top, 6)
            } else if controlSubTab == 1 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            HotkeyRecorderRow(
                                label: tr("打印:", "Print:"),
                                binding: $prefs.config.inAppPrintHotkey,
                                isRegistered: prefs.config.inAppPrintHotkey.isEnabled,
                                onChanged: { prefs.persistToDisk() }
                            )
                            Button(tr("内部快捷键", "Internal shortcuts")) {
                                showInternalShortcutsSheet = true
                            }
                        }

                        GroupBox(tr("切换到标注工具（默认留空对齐原版 Snipaste，可按需绑定单键或组合键）", "Switch to Annotation Tool (Unbound by default like Snipaste; bind single keys or modifiers)")) {
                            VStack(alignment: .leading, spacing: 7) {
                                HotkeyRecorderRow(
                                    label: tr("矩形:", "Rectangle:"),
                                    binding: $prefs.config.toolRectangleHotkey,
                                    isRegistered: prefs.config.toolRectangleHotkey.isEnabled,
                                    onChanged: { prefs.persistToDisk() }
                                )
                                HotkeyRecorderRow(
                                    label: tr("椭圆:", "Ellipse:"),
                                    binding: $prefs.config.toolEllipseHotkey,
                                    isRegistered: prefs.config.toolEllipseHotkey.isEnabled,
                                    onChanged: { prefs.persistToDisk() }
                                )
                                HotkeyRecorderRow(
                                    label: tr("折线:", "Line:"),
                                    binding: $prefs.config.toolLineHotkey,
                                    isRegistered: prefs.config.toolLineHotkey.isEnabled,
                                    onChanged: { prefs.persistToDisk() }
                                )
                                HotkeyRecorderRow(
                                    label: tr("箭头:", "Arrow:"),
                                    binding: $prefs.config.toolArrowHotkey,
                                    isRegistered: prefs.config.toolArrowHotkey.isEnabled,
                                    onChanged: { prefs.persistToDisk() }
                                )
                                HotkeyRecorderRow(
                                    label: tr("画笔:", "Pencil:"),
                                    binding: $prefs.config.toolPencilHotkey,
                                    isRegistered: prefs.config.toolPencilHotkey.isEnabled,
                                    onChanged: { prefs.persistToDisk() }
                                )
                                HotkeyRecorderRow(
                                    label: tr("记号笔:", "Marker pen:"),
                                    binding: $prefs.config.toolMarkerHotkey,
                                    isRegistered: prefs.config.toolMarkerHotkey.isEnabled,
                                    onChanged: { prefs.persistToDisk() }
                                )
                                HotkeyRecorderRow(
                                    label: tr("马赛克/模糊:", "Mosaic / Blur:"),
                                    binding: $prefs.config.toolMosaicHotkey,
                                    isRegistered: prefs.config.toolMosaicHotkey.isEnabled,
                                    onChanged: { prefs.persistToDisk() }
                                )
                                HotkeyRecorderRow(
                                    label: tr("文本:", "Text:"),
                                    binding: $prefs.config.toolTextHotkey,
                                    isRegistered: prefs.config.toolTextHotkey.isEnabled,
                                    onChanged: { prefs.persistToDisk() }
                                )
                                HotkeyRecorderRow(
                                    label: tr("序号:", "Counter:"),
                                    binding: $prefs.config.toolCounterHotkey,
                                    isRegistered: prefs.config.toolCounterHotkey.isEnabled,
                                    onChanged: { prefs.persistToDisk() }
                                )
                                HotkeyRecorderRow(
                                    label: tr("橡皮擦:", "Eraser:"),
                                    binding: $prefs.config.toolEraserHotkey,
                                    isRegistered: prefs.config.toolEraserHotkey.isEnabled,
                                    onChanged: { prefs.persistToDisk() }
                                )
                            }
                            .padding(6)
                        }
                    }
                    .padding(.trailing, 6)
                }
            } else {
                GroupBox(tr("贴图操作", "Pin Mouse Operations")) {
                    VStack(alignment: .leading, spacing: 8) {
                        wheelBindingRow(tr("贴图缩放:", "Zoom image:"), binding: $prefs.config.mouseZoomPin)
                        wheelBindingRow(tr("调整透明度:", "Opacity:"), binding: $prefs.config.mouseOpacityPin)
                        clickBindingRow(tr("关闭贴图:", "Close image:"), binding: $prefs.config.mouseClosePin)
                        clickBindingRow(tr("重置贴图:", "Reset image:"), binding: $prefs.config.mouseResetPin)
                        clickBindingRow(tr("快速缩略图:", "Thumbnail:"), binding: $prefs.config.mouseQuickThumbnailPin)
                        clickBindingRow(tr("选区缩略图:", "Crop thumb:"), binding: $prefs.config.mouseRegionThumbnailPin)
                        clickBindingRow(tr("复制文本:", "Copy text:"), binding: $prefs.config.mouseCopyTextPin)

                        HStack {
                            Spacer()
                            Text(tr("* 如有冲突，由上至下优先匹配", "* Top-to-bottom priority when bindings overlap"))
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                        }
                        .padding(.top, 4)
                    }
                    .padding(8)
                }
            }

            Spacer()
            restoreDefaultsFooter { prefs.resetControlDefaults() }
        }
    }

    private func wheelBindingRow(_ label: String, binding: Binding<PinWheelBinding>) -> some View {
        HStack(spacing: 6) {
            Text(label).frame(width: 100, alignment: .trailing)
            Picker("", selection: binding.mod1) {
                ForEach(PinModifierOption.allCases, id: \.self) { m in Text(m.displayName).tag(m) }
            }.labelsHidden().frame(width: 72)
            Text("+")
            Picker("", selection: binding.mod2) {
                ForEach(PinModifierOption.allCases, id: \.self) { m in Text(m.displayName).tag(m) }
            }.labelsHidden().frame(width: 72)
            Text("+")
            Picker("", selection: binding.wheel) {
                ForEach(PinScrollTrigger.allCases, id: \.self) { w in Text(w.displayName).tag(w) }
            }.labelsHidden().frame(width: 120)
            Text(tr("或", "or"))
            Picker("", selection: binding.keyStep) {
                ForEach(PinKeyStepTrigger.allCases, id: \.self) { k in Text(k.displayName).tag(k) }
            }.labelsHidden().frame(width: 78)
        }
    }

    private func clickBindingRow(_ label: String, binding: Binding<PinClickBinding>) -> some View {
        HStack(spacing: 6) {
            Text(label).frame(width: 100, alignment: .trailing)
            Picker("", selection: binding.mod) {
                ForEach(PinModifierOption.allCases, id: \.self) { m in Text(m.displayName).tag(m) }
            }.labelsHidden().frame(width: 72)
            Text("+")
            Picker("", selection: binding.trigger) {
                ForEach(PinMouseTrigger.allCases, id: \.self) { t in Text(t.displayName).tag(t) }
            }.labelsHidden().frame(width: 165)
        }
    }

    // MARK: - 7. OCR & Translation Tab

    private var ocrTabView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Spacer()
                Picker("", selection: $ocrSubTab) {
                    Text(tr("文字识别 (OCR)", "Text Recognition (OCR)")).tag(0)
                    Text(tr("文本翻译", "Translation")).tag(1)
                }
                .pickerStyle(.segmented)
                .frame(width: 300)
                Spacer()
            }

            if ocrSubTab == 0 {
                ocrEngineConfigSection
            } else {
                translationEngineConfigSection
            }

            Spacer()
            restoreDefaultsFooter { prefs.resetOCRDefaults() }
        }
    }

    private var ocrEngineConfigSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(
                tr("启用 OCR 文字识别功能（关闭后将从截屏/贴图工具栏与右键菜单隐藏，且不响应 ⌘O）", "Enable OCR Text Recognition (hide from toolbars & pin menu and disable ⌘O when off)"),
                isOn: Binding(
                    get: { prefs.config.enableOCR },
                    set: { enabled in
                        prefs.config.enableOCR = enabled
                        if !enabled {
                            OCRResultWindowController.shared.dismiss()
                        }
                    }
                )
            )
            .font(.system(size: 13, weight: .medium))

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Text(tr("默认识别引擎:", "Default OCR engine:"))
                        .font(.system(size: 13, weight: .medium))
                    Picker("", selection: $prefs.config.ocrPrimaryEngine) {
                        ForEach(OCREngineType.allCases, id: \.self) { eng in
                            Text(eng.displayName).tag(eng)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: .infinity)
                }

                Toggle(
                    tr("识别完成后自动复制文字到剪贴板（同时弹出可编辑结果浮窗）", "Auto-copy recognized text to clipboard (and show editable side card)"),
                    isOn: $prefs.config.ocrAutoCopyResult
                )

                if prefs.config.ocrPrimaryEngine == .systemVision {
                    GroupBox(tr("系统 Vision 引擎 (Swift 脚本优先)", "Apple Vision Engine (Built-in Swift Helper)")) {
                        VStack(alignment: .leading, spacing: 11) {
                            HStack(spacing: 8) {
                                Text(tr("识别语种:", "Languages:")).frame(width: 90, alignment: .trailing)
                                TextField("zh-Hans,zh-Hant,en-US", text: $prefs.config.ocrVisionLanguages)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12.5, design: .monospaced))
                            }

                            HStack(spacing: 8) {
                                Text(tr("自定义脚本:", "Custom script:")).frame(width: 90, alignment: .trailing)
                                TextField(
                                    tr("留空默认使用内置 vision_ocr.swift，也可指定外部 .swift 脚本", "Leave empty to use built-in vision_ocr.swift, or choose a custom .swift script"),
                                    text: $prefs.config.ocrCustomVisionScriptPath
                                )
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                                if !prefs.config.ocrCustomVisionScriptPath.isEmpty {
                                    Button(tr("清空", "Clear")) {
                                        prefs.config.ocrCustomVisionScriptPath = ""
                                    }
                                }
                                Button(tr("选择...", "Browse...")) {
                                    chooseVisionScriptFile()
                                }
                            }

                            Text(
                                tr(
                                    "说明：默认直接调用随应用预编译的 macOS 原生 Vision 脚本引擎，无需联网、毫秒级响应。",
                                    "Note: Uses the precompiled native macOS Vision engine bundled inside Gecko—100% offline with millisecond latency."
                                )
                            )
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                            .padding(.leading, 98)
                        }
                        .padding(8)
                    }
                } else {
                    GroupBox(tr("OpenAI 兼容多模态大模型配置 (/v1/chat/completions)", "OpenAI-Compatible Multimodal LLM (/v1/chat/completions)")) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text("Base URL:").frame(width: 74, alignment: .trailing)
                                TextField("https://api.openai.com/v1", text: $prefs.config.ocrLLMBaseURL)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12.5, design: .monospaced))
                            }
                            HStack(spacing: 8) {
                                Text("API Key:").frame(width: 74, alignment: .trailing)
                                if showAPIKeyPlaintext {
                                    TextField(tr("sk-... (本地服务可留空)", "sk-... (Optional for localhost)"), text: $prefs.config.ocrLLMAPIKey)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12.5, design: .monospaced))
                                } else {
                                    SecureField(tr("sk-... (本地服务可留空)", "sk-... (Optional for localhost)"), text: $prefs.config.ocrLLMAPIKey)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12.5, design: .monospaced))
                                }
                                Button(showAPIKeyPlaintext ? tr("隐藏", "Hide") : tr("显示", "Show")) {
                                    showAPIKeyPlaintext.toggle()
                                }
                                .frame(width: 54)
                            }
                            HStack(spacing: 8) {
                                Text("Model:").frame(width: 74, alignment: .trailing)
                                TextField("gpt-4o-mini / gemma4:12b / qwen-vl-max", text: $prefs.config.ocrLLMModel)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12.5, design: .monospaced))
                            }
                            HStack(alignment: .top, spacing: 8) {
                                Text("Prompt:").frame(width: 74, alignment: .trailing)
                                    .padding(.top, 5)
                                TextEditor(text: $prefs.config.ocrLLMPrompt)
                                    .font(.system(size: 12.5))
                                    .frame(height: 66)
                                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
                            }
                            HStack(spacing: 10) {
                                Spacer().frame(width: 74)
                                Button {
                                    testLLMConnectivity()
                                } label: {
                                    HStack(spacing: 5) {
                                        if isTestingLLM { ProgressView().controlSize(.small) }
                                        Text(tr("测试接口连通性", "Test Connection"))
                                    }
                                }
                                .disabled(isTestingLLM || !prefs.isLLMConfigured)

                                if let status = llmTestStatus {
                                    Text(status)
                                        .font(.system(size: 11.5))
                                        .foregroundColor((status.contains("成功") || status.lowercased().contains("connected") || status.lowercased().contains("ok") || status.contains("200")) ? .green : .orange)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                        }
                        .padding(8)
                    }
                }
            }
            .disabled(!prefs.config.enableOCR)
            .opacity(prefs.config.enableOCR ? 1.0 : 0.55)
        }
    }

    private var translationEngineConfigSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Text(tr("默认翻译引擎:", "Translation engine:"))
                    .font(.system(size: 13, weight: .medium))
                Picker("", selection: $prefs.config.translationPrimaryEngine) {
                    ForEach(TranslationEngineType.allCases, id: \.self) { eng in
                        Text(eng.displayName).tag(eng)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity)
            }

            HStack(spacing: 12) {
                Text(tr("默认翻译方向:", "Default direction:"))
                    .font(.system(size: 13, weight: .medium))
                Picker("", selection: $prefs.config.translationDefaultDirection) {
                    ForEach(TranslationDirectionOption.allCases, id: \.self) { dir in
                        Text(dir.displayName).tag(dir)
                    }
                }
                .labelsHidden()
                .frame(width: 240)
            }

            if prefs.config.translationPrimaryEngine == .appleTranslation {
                GroupBox(tr("macOS 原生 Swift Translation 框架 (TranslationSession)", "Apple Translation Framework (TranslationSession)")) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: applePackZhEnStatus == .installed ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                                .foregroundColor(applePackZhEnStatus == .installed ? .green : .orange)
                            Text(
                                applePackZhEnStatus == .installed
                                    ? tr("中文 ⇄ 英文 离线翻译语言包：已安装就绪", "Chinese ⇄ English offline translation pack: Installed & Ready")
                                    : tr("中文 ⇄ 英文 离线翻译语言包：本地尚未下载", "Chinese ⇄ English offline translation pack: Not downloaded yet")
                            )
                            .font(.system(size: 12.5, weight: .medium))
                            Spacer()
                        }

                        HStack(spacing: 10) {
                            if applePackZhEnStatus != .installed {
                                Button {
                                    triggerPreferencesApplePackDownload()
                                } label: {
                                    HStack(spacing: 5) {
                                        if isInstallingApplePack { ProgressView().controlSize(.small) }
                                        Text(tr("立即触发下载安装", "Download Language Pack"))
                                    }
                                }
                                .disabled(isInstallingApplePack)
                            }

                            Button(tr("打开系统翻译语言设置...", "System Translation Settings...")) {
                                TranslationService.openSystemTranslationSettings()
                            }

                            Button(tr("刷新状态", "Refresh")) {
                                refreshAppleTranslationPackStatus()
                            }
                        }

                        Text(
                            tr(
                                "说明：系统 TranslationSession 完全在本地神经网络运行，无需消耗 Token；若未安装对应语言包，点击 OCR 结果窗下方的「翻译」按钮时也会直接提醒并支持一键触发安装。",
                                "Note: Apple TranslationSession runs 100% on-device. If a language pack is missing, clicking Translate in the OCR window will also prompt and offer one-click installation."
                            )
                        )
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                    }
                    .padding(10)
                }
                .onAppear {
                    refreshAppleTranslationPackStatus()
                }
            } else {
                GroupBox(tr("OpenAI 兼容大模型翻译配置 (/v1/chat/completions)", "OpenAI-Compatible LLM Translation (/v1/chat/completions)")) {
                    VStack(alignment: .leading, spacing: 9) {
                        Toggle(
                            tr("直接复用 OCR 的大模型接口配置 (Base URL / API Key / Model)", "Reuse OCR's OpenAI LLM endpoint (Base URL / API Key / Model)"),
                            isOn: $prefs.config.translationReuseOCRLLM
                        )

                        if !prefs.config.translationReuseOCRLLM {
                            HStack(spacing: 8) {
                                Text("Base URL:").frame(width: 74, alignment: .trailing)
                                TextField("https://api.openai.com/v1", text: $prefs.config.translationLLMBaseURL)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12, design: .monospaced))
                            }
                            HStack(spacing: 8) {
                                Text("API Key:").frame(width: 74, alignment: .trailing)
                                if showTranslationAPIKeyPlaintext {
                                    TextField(tr("sk-... (本地服务可留空)", "sk-... (Optional for localhost)"), text: $prefs.config.translationLLMAPIKey)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12, design: .monospaced))
                                } else {
                                    SecureField(tr("sk-... (本地服务可留空)", "sk-... (Optional for localhost)"), text: $prefs.config.translationLLMAPIKey)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 12, design: .monospaced))
                                }
                                Button(showTranslationAPIKeyPlaintext ? tr("隐藏", "Hide") : tr("显示", "Show")) {
                                    showTranslationAPIKeyPlaintext.toggle()
                                }
                                .frame(width: 54)
                            }
                            HStack(spacing: 8) {
                                Text("Model:").frame(width: 74, alignment: .trailing)
                                TextField("gpt-4o-mini / deepseek-chat / qwen-plus", text: $prefs.config.translationLLMModel)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12, design: .monospaced))
                            }
                        }

                        HStack(alignment: .top, spacing: 8) {
                            Text("Prompt:").frame(width: 74, alignment: .trailing)
                                .padding(.top, 4)
                            TextEditor(text: $prefs.config.translationLLMPrompt)
                                .font(.system(size: 12))
                                .frame(height: 68)
                                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
                        }
                    }
                    .padding(10)
                }
            }
        }
    }

    private func refreshAppleTranslationPackStatus() {
        Task { @MainActor in
            let pair = ResolvedTranslationPair(sourceIdentifier: "zh-Hans", targetIdentifier: "en")
            self.applePackZhEnStatus = await TranslationService.checkAppleAvailability(for: pair)
        }
    }

    private func triggerPreferencesApplePackDownload() {
        isInstallingApplePack = true
        let pair = ResolvedTranslationPair(sourceIdentifier: "zh-Hans", targetIdentifier: "en")
        Task { @MainActor in
            _ = try? await TranslationService.downloadApplePackAndTranslate(text: "", pair: pair)
            self.applePackZhEnStatus = await TranslationService.checkAppleAvailability(for: pair)
            self.isInstallingApplePack = false
        }
    }

    // MARK: - 8. 关于 Tab / About Tab

    private var appShortVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.1"
    }

    private var aboutTabView: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("Gecko 截图、贴图与录屏工具", "Gecko Snip, Pin & Screen Recorder"))
                        .font(.system(size: 16, weight: .bold))
                    Text(tr("版本 \(appShortVersion) · macOS 原生 Swift + AppKit + ScreenCaptureKit + Vision + Translation", "Version \(appShortVersion) · Native macOS Swift + AppKit + ScreenCaptureKit + Vision + Translation"))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
            .padding(.top, 2)

            GroupBox(tr("应用权限一览 (均按需启用，点击可前往开启，状态实时刷新)", "App Permissions (All On-Demand · Live Status)")) {
                VStack(alignment: .leading, spacing: 8) {
                    permissionStatusRow(
                        icon: "record.circle",
                        title: tr("录屏与系统录音权限", "Screen & System Audio Recording"),
                        detail: tr(
                            "用于视频/GIF 录制、滚动长截图、全屏定格及像素放大镜取色（不开启时基础选区截图/标注/贴图/OCR 仍可用）",
                            "Used for MP4/GIF recording, scrolling long screenshot, and pixel loupe (basic snip/pin/OCR work without it)"
                        ),
                        isEnabled: permissions.screenRecordingEnabled
                    ) {
                        _ = PermissionsManager.requestScreenRecordingPermission()
                        PermissionsManager.openScreenRecordingSettings()
                        permissions.refreshAll()
                    }

                    Divider()

                    permissionStatusRow(
                        icon: "figure.wave.circle",
                        title: tr("辅助功能权限", "Accessibility"),
                        detail: tr(
                            "用于截屏时自动识别窗口内部按钮/UI 子元素，以及长截图 A 键自动匀速滚屏",
                            "Used for auto-detecting inner window UI elements and Long Screenshot Auto-Scroll (A)"
                        ),
                        isEnabled: permissions.accessibilityEnabled
                    ) {
                        _ = PermissionsManager.requestAccessibilityPermission(prompt: true)
                        PermissionsManager.openAccessibilitySettings()
                        permissions.refreshAll()
                    }

                    Divider()

                    permissionStatusRow(
                        icon: "mic.circle",
                        title: tr("麦克风权限", "Microphone"),
                        detail: tr(
                            "仅在录屏子工具栏打开「麦克风」开关同步录制人声讲解时使用",
                            "Only used when Microphone voiceover is toggled on in the video recording bar"
                        ),
                        isEnabled: permissions.microphoneEnabled
                    ) {
                        Task { @MainActor in
                            _ = await PermissionsManager.enableMicrophonePermission()
                            permissions.refreshAll()
                        }
                    }

                    Divider()

                    permissionStatusRow(
                        icon: "bell.circle",
                        title: tr("系统通知权限", "Notifications"),
                        detail: tr(
                            "用于「快捷保存 (⇧⌘S)」保存成功后的桌面横幅通知提醒",
                            "Used for desktop banner notifications after Quick Save (⇧⌘S)"
                        ),
                        isEnabled: permissions.notificationsEnabled
                    ) {
                        Task { @MainActor in
                            _ = await PermissionsManager.enableNotificationPermission()
                            permissions.refreshAll()
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }

            GroupBox(tr("核心快捷提示", "Quick Tips")) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr("• 截屏工具栏点击「OCR (⌘O)」可提取文字并支持一键中英自动互译（系统离线 TranslationSession / LLM）", "• Click OCR (⌘O) to extract text and translate automatically via on-device TranslationSession or LLM"))
                    Text(tr("• 点击「长截图 (L)」向下展开滚动拼接栏（支持 A 自动滚屏、J/K 首尾裁剪、纵/横向长图）；点击「录屏 (G)」支持边录边画图", "• Click Long Screenshot (L) for scrolling capture (A auto-scroll, J/K trim); click Record (G) to record MP4/GIF with live drawing"))
                    Text(tr("• 贴图支持滚轮缩放、⌘+滚轮透明度、1/2 旋转、3/4 翻转、⇧+双击缩略图、右键拖拽选区缩略图", "• Pins support wheel zoom, ⌘+wheel opacity, 1/2 rotate, 3/4 flip, ⇧+double-click thumbnail, and right-drag crop"))
                }
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .onAppear {
            permissions.startLivePolling()
        }
        .onDisappear {
            permissions.stopLivePolling()
        }
    }

    private func permissionStatusRow(
        icon: String,
        title: String,
        detail: String,
        isEnabled: Bool,
        onEnableClicked: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: isEnabled ? "checkmark.circle.fill" : icon)
                .font(.system(size: 17))
                .foregroundColor(isEnabled ? .green : .secondary)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }

            Spacer()

            if isEnabled {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                    Text(tr("已开启", "Enabled"))
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundColor(.green)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.green.opacity(0.14))
                )
            } else {
                Button(tr("去开启", "Enable")) {
                    onEnableClicked()
                }
                .controlSize(.small)
            }
        }
    }

    // MARK: - Helpers

    private func restoreDefaultsFooter(action: @escaping () -> Void) -> some View {
        HStack {
            Spacer()
            Button(tr("恢复默认", "Restore defaults"), action: action)
        }
    }

    private func hexColorBinding(_ keyPath: WritableKeyPath<GeckoConfigPayload, String>) -> Binding<Color> {
        Binding<Color>(
            get: {
                let hex = prefs.config[keyPath: keyPath]
                return Color(nsColor: NSColor.fromHex(hex) ?? .systemBlue)
            },
            set: { newColor in
                prefs.config[keyPath: keyPath] = NSColor(newColor).hexString
            }
        )
    }

    private func chooseNewYAMLConfigPath() {
        let panel = NSSavePanel()
        panel.title = tr("选择 YAML 配置文件存储位置", "Choose YAML Config File Location")
        panel.nameFieldStringValue = "config.yaml"
        panel.allowedContentTypes = [.yaml]
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            var finalURL = url
            let ext = finalURL.pathExtension.lowercased()
            if ext != "yaml" && ext != "yml" {
                finalURL = finalURL.deletingPathExtension().appendingPathExtension("yaml")
            }
            prefs.configFilePath = PathFormatter.abbreviateWithTilde(finalURL.path)
        }
    }

    private func chooseSoundFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.wav, .aiff, .mp3, .audio]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            prefs.config.soundFilePath = PathFormatter.abbreviateWithTilde(url.path)
        }
    }

    private func chooseVisionScriptFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            prefs.config.ocrCustomVisionScriptPath = PathFormatter.abbreviateWithTilde(url.path)
        }
    }

    private func openParentDirectory(ofTemplate template: String) {
        let expanded = (OutputNaming.expandPattern(template) as NSString).expandingTildeInPath
        let dir = URL(fileURLWithPath: expanded).deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    private func chooseOutputFolder(for binding: Binding<String>) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let dirURL = panel.url {
            let currentName = URL(fileURLWithPath: binding.wrappedValue).lastPathComponent
            let name = currentName.isEmpty ? "Gecko_$yyyy-MM-dd_HH-mm-ss$.png" : currentName
            binding.wrappedValue = PathFormatter.abbreviateWithTilde(dirURL.appendingPathComponent(name).path)
        }
    }

    private func testLLMConnectivity() {
        isTestingLLM = true
        llmTestStatus = tr("正在请求...", "Testing...")
        let cfg = OpenAICompatibleOCRConfig(
            baseURL: prefs.config.ocrLLMBaseURL,
            apiKey: prefs.config.ocrLLMAPIKey,
            model: prefs.config.ocrLLMModel,
            prompt: prefs.config.ocrLLMPrompt
        )
        Task { @MainActor in
            do {
                let msg = try await OCRService.testLLMConnection(config: cfg)
                self.llmTestStatus = msg
            } catch {
                self.llmTestStatus = error.localizedDescription
            }
            self.isTestingLLM = false
        }
    }
}

struct InternalShortcutsReferenceView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var prefs = AppPreferences.shared

    private var items: [(String, String)] {
        [
            (tr("Tab (标注态 / 探测态)", "Tab (Editing / Detecting)"), tr("编辑态快速切换 矩形⇄椭圆、箭头⇄直线、马赛克⇄模糊；探测态切换 窗口检测⇄子元素检测", "Switch Rect⇄Ellipse, Arrow⇄Line, Mosaic⇄Blur while editing; toggle Window⇄Element detection")),
            (tr("滚轮 或 1/2 或 [/]", "Wheel or 1/2 or [/]"), tr("标注编辑模式下减小 / 增大当前工具的独立笔触粗细或字号", "Decrease / increase active annotation tool's independent stroke width or font size")),
            (tr("Space 空格 (截屏 / 贴图)", "Space (Snip / Pin)"), tr("显示 / 隐藏标注工具条", "Show / hide the annotation paint toolbar")),
            (tr("⌘T / F3 (截屏态)", "⌘T / F3 (Snipping)"), tr("将当前选区及标注原地贴到屏幕上成为悬浮贴图", "Pin current selection and annotations directly to screen")),
            (tr("Shift / C (截屏态)", "Shift / C (Snipping)"), tr("放大镜切换 RGB/HEX 格式；按 C 复制光标色值；拖拽时按住 Shift 锁定正方形/正圆/45°", "Toggle RGB/HEX; C copies pixel color; hold Shift to constrain square/circle/45°")),
            (tr("R / , / . (截屏态)", "R / , / . (Snipping)"), tr("R 恢复上一次成功截屏区域；, / . 向前 / 向后回溯历史截屏与标注记录", "R reuses last snipping region; , / . replay previous / next snip history")),
            (tr("WASD / ↑↓←→", "WASD / ↑↓←→"), tr("探测态 1px 微移鼠标指针；选区态方向键 1px 平移（配 ⇧ 收缩 / ⌘ 扩大 1px）", "1px cursor nudge in detection mode; arrow keys move/shrink(⇧)/expand(⌘) selection 1px")),
            (tr("L / G / ⌘O (截屏态)", "L / G / ⌘O (Snipping)"), tr("L 展开滚动长截图栏（A 自动滚屏、J/K 裁剪）；G 展开边录边画录屏栏；⌘O 文字识别与翻译", "L: Scrolling Long Screenshot; G: Live Video/GIF Recording; ⌘O: OCR & Translation")),
            ("⌘S / ⇧⌘S", tr("手动另存为文件 / 免弹窗直接快捷保存", "Save as file / Quick save without dialog")),
            (tr("1 / 2 / 3 / 4 / 5 / 6 (贴图)", "1 / 2 / 3 / 4 / 5 / 6 (Pin)"), tr("1 顺时针 90° / 2 逆时针 90° / 3 水平翻转 / 4 垂直翻转 / 5 灰度显示 / 6 反色显示", "1 CW 90° / 2 CCW 90° / 3 Flip H / 4 Flip V / 5 Grayscale / 6 Invert color")),
            (tr("⌥ + 左键拖拽 (贴图态)", "⌥ + Left-Drag (On Pin)"), tr("将贴图作为 PNG 文件直接拖拽到 Finder、聊天窗口或浏览器", "Drag pin out as a PNG file directly into Finder, chat apps, or browser")),
            (tr("Esc / ⇧Esc (贴图态)", "Esc / ⇧Esc (On Pin)"), tr("关闭当前贴图（可恢复）/ 彻底销毁当前贴图", "Close current pin (recoverable) / Destroy permanently"))
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(tr("Gecko 内部快捷键一览 (对齐 Snipaste)", "Gecko Internal Shortcuts Reference"))
                    .font(.system(size: 15, weight: .bold))
                Spacer()
                Button(tr("关闭", "Close")) { dismiss() }
            }
            Divider()
            ForEach(items, id: \.0) { pair in
                HStack(alignment: .top) {
                    Text(pair.0)
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .frame(width: 175, alignment: .leading)
                    Text(pair.1)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(18)
        .frame(width: 560)
    }
}

@MainActor
public final class PreferencesWindowController: NSObject, NSWindowDelegate {
    public static let shared = PreferencesWindowController()

    private var window: NSWindow?
    private let navState = PreferencesNavigationState()

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(
            forName: .geckoLanguageDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.window?.title = tr("Gecko 首选项", "Gecko Preferences")
            }
        }
    }

    public func show(tab: PreferencesTopTab? = nil) {
        if let tab = tab {
            navState.selectedTab = tab
        }

        if window == nil {
            let hosting = NSHostingView(rootView: PreferencesRootView(nav: navState))
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 680, height: 555),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            win.title = tr("Gecko 首选项", "Gecko Preferences")
            win.isReleasedWhenClosed = false
            win.delegate = self
            win.center()
            win.contentView = hosting
            self.window = win
        }
        window?.title = tr("Gecko 首选项", "Gecko Preferences")

        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    public func windowWillClose(_ notification: Notification) {
        // Release the 8-tab SwiftUI view graph and Retina window backing IOSurface when Preferences is closed!
        window?.contentView = nil
        window = nil
    }
}
