import AppKit
import Carbon
import Combine
import Foundation
import ServiceManagement

// MARK: - Enums Matching All 13 Snipaste Preferences Screens

public enum PathFormatter {
    /// Converts `/Users/<username>/...` to `~/...` for clean UI display & storage.
    public static func abbreviateWithTilde(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if trimmed.hasPrefix("~") { return trimmed }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if trimmed == home {
            return "~"
        }
        if trimmed.hasPrefix(home + "/") {
            return "~" + String(trimmed.dropFirst(home.count))
        }
        return (trimmed as NSString).abbreviatingWithTildeInPath
    }

    public static func expandTilde(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }
}

public enum AppDisplayLanguage: String, CaseIterable, Codable {
    case zhHans = "zh-Hans"
    case en = "en"

    public var displayName: String {
        switch self {
        case .zhHans: return "简体中文"
        case .en: return "English"
        }
    }
}

public enum ColorDisplayFormat: String, CaseIterable, Codable {
    case rgb = "RGB"
    case hex = "HEX"

    public mutating func toggle() {
        self = (self == .hex) ? .rgb : .hex
    }
}

public enum MagnifierColorSpaceOption: String, CaseIterable, Codable {
    case sRGB = "sRGB"
    case displayNative = "Display"

    public var displayName: String {
        switch self {
        case .sRGB: return "sRGB"
        case .displayNative: return tr("显示器原生色彩空间", "Display Native")
        }
    }
}

public enum SnipQuickActionType: String, CaseIterable, Codable {
    case none = "none"
    case copyToClipboard = "copy"
    case pinToScreen = "pin"
    case quickSave = "quickSave"
    case saveAs = "saveAs"
    case ocr = "ocr"

    public var displayName: String {
        switch self {
        case .none: return tr("无", "None")
        case .copyToClipboard: return tr("复制到剪贴板", "Copy to clipboard")
        case .pinToScreen: return tr("贴到屏幕", "Pin to screen")
        case .quickSave: return tr("快捷保存", "Quick save")
        case .saveAs: return tr("另存为文件", "Save as file")
        case .ocr: return tr("文字识别 (OCR)", "Extract text (OCR)")
        }
    }
}

public enum PinModifierOption: String, CaseIterable, Codable {
    case none = "none"
    case command = "cmd"
    case shift = "shift"
    case option = "opt"
    case control = "ctrl"

    public var displayName: String {
        switch self {
        case .none: return tr("无", "None")
        case .command: return "⌘"
        case .shift: return "⇧"
        case .option: return "⌥"
        case .control: return "⌃"
        }
    }

    public var eventFlag: NSEvent.ModifierFlags {
        switch self {
        case .none: return []
        case .command: return .command
        case .shift: return .shift
        case .option: return .option
        case .control: return .control
        }
    }
}

public enum PinMouseTrigger: String, CaseIterable, Codable {
    case leftDoubleClick = "leftDoubleClick"
    case middleClick = "middleClick"
    case rightClick = "rightClick"
    case rightDrag = "rightDrag"

    public var displayName: String {
        switch self {
        case .leftDoubleClick: return tr("左键双击", "Left double-click")
        case .middleClick: return tr("中键单击", "Middle click")
        case .rightClick: return tr("右键单击", "Right click")
        case .rightDrag: return tr("鼠标右键拖拽", "Right button drag")
        }
    }
}

public enum PinScrollTrigger: String, CaseIterable, Codable {
    case mouseWheel = "wheel"
    case none = "none"

    public var displayName: String {
        switch self {
        case .mouseWheel: return tr("鼠标滚轮", "Mouse wheel")
        case .none: return tr("无", "None")
        }
    }
}

public enum PinKeyStepTrigger: String, CaseIterable, Codable {
    case plusMinus = "plusMinus"
    case none = "none"

    public var displayName: String {
        switch self {
        case .plusMinus: return "+/-"
        case .none: return tr("无", "None")
        }
    }
}

public struct PinWheelBinding: Codable, Equatable {
    public var mod1: PinModifierOption
    public var mod2: PinModifierOption
    public var wheel: PinScrollTrigger
    public var keyStep: PinKeyStepTrigger

    public init(
        mod1: PinModifierOption,
        mod2: PinModifierOption,
        wheel: PinScrollTrigger = .mouseWheel,
        keyStep: PinKeyStepTrigger = .plusMinus
    ) {
        self.mod1 = mod1
        self.mod2 = mod2
        self.wheel = wheel
        self.keyStep = keyStep
    }

    public var requiredFlags: NSEvent.ModifierFlags {
        mod1.eventFlag.union(mod2.eventFlag)
    }

    public func matchesScroll(flags: NSEvent.ModifierFlags) -> Bool {
        guard wheel == .mouseWheel else { return false }
        let relevant = flags.intersection([.command, .shift, .option, .control])
        return relevant == requiredFlags
    }
}

public struct PinClickBinding: Codable, Equatable {
    public var mod: PinModifierOption
    public var trigger: PinMouseTrigger

    public init(mod: PinModifierOption, trigger: PinMouseTrigger) {
        self.mod = mod
        self.trigger = trigger
    }

    public func matches(trigger candidate: PinMouseTrigger, flags: NSEvent.ModifierFlags) -> Bool {
        guard trigger == candidate else { return false }
        let relevant = flags.intersection([.command, .shift, .option, .control])
        return relevant == mod.eventFlag
    }
}

public enum PinDoubleClickAction: String, CaseIterable, Codable {
    case toggleThumbnail = "thumbnail"
    case closePin = "close"
}

public enum OCREngineType: String, CaseIterable, Codable, Sendable {
    case systemVision = "vision"
    case openAICompatibleLLM = "llm"

    public var displayName: String {
        switch self {
        case .systemVision:
            return tr("系统 Vision (Swift 脚本引擎，极速离线)", "Apple Vision (Built-in Swift engine, fast offline)")
        case .openAICompatibleLLM:
            return tr("OpenAI 兼容多模态大模型 (Vision LLM)", "OpenAI-Compatible Multimodal LLM")
        }
    }
}

public enum RecordingExportFormat: String, CaseIterable, Codable, Sendable {
    case mp4 = "mp4"
    case gif = "gif"

    public var displayName: String {
        switch self {
        case .mp4: return tr("MP4 视频", "MP4 Video")
        case .gif: return tr("GIF 动图", "Animated GIF")
        }
    }
}

public enum RecordingQualityOption: String, CaseIterable, Codable, Sendable {
    case standard = "standard"
    case high = "high"
    case ultra = "ultra"

    public var displayName: String {
        switch self {
        case .standard: return tr("标准 (体积更小)", "Standard (Smaller)")
        case .high: return tr("高画质 (推荐)", "High (Recommended)")
        case .ultra: return tr("超清高码率", "Ultra (High Bitrate)")
        }
    }

    public var bitsPerPixelFactor: Double {
        switch self {
        case .standard: return 0.10
        case .high: return 0.22
        case .ultra: return 0.40
        }
    }
}

public struct HotkeyBinding: Codable, Equatable {
    public var keyCode: UInt32
    public var carbonModifiers: UInt32
    public var isEnabled: Bool

    public init(keyCode: UInt32, carbonModifiers: UInt32 = 0, isEnabled: Bool = true) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.isEnabled = isEnabled
    }

    public static let unbound = HotkeyBinding(keyCode: 0, carbonModifiers: 0, isEnabled: false)

    // Snipaste factory defaults (matching user choice A2: default Snip = F1, customizable to ^⌘A)
    public static let defaultSnip = HotkeyBinding(keyCode: UInt32(kVK_F1), carbonModifiers: 0)
    public static let defaultSnipAndCopy = HotkeyBinding(keyCode: UInt32(kVK_F1), carbonModifiers: UInt32(cmdKey))
    public static let defaultCustomSnip = HotkeyBinding(keyCode: UInt32(kVK_F1), carbonModifiers: UInt32(shiftKey))
    public static let defaultPin = HotkeyBinding(keyCode: UInt32(kVK_F3), carbonModifiers: 0)
    public static let defaultTogglePins = HotkeyBinding(keyCode: UInt32(kVK_F3), carbonModifiers: UInt32(shiftKey))
    public static let defaultSwitchPinGroup = HotkeyBinding(keyCode: UInt32(kVK_F3), carbonModifiers: UInt32(cmdKey))
    public static let defaultToggleClickThrough = HotkeyBinding.unbound
    public static let defaultPrintInApp = HotkeyBinding(keyCode: UInt32(kVK_ANSI_P), carbonModifiers: UInt32(cmdKey))

    public var displayString: String {
        guard isEnabled else { return "" }
        var parts = ""
        if (carbonModifiers & UInt32(controlKey)) != 0 { parts += "⌃" }
        if (carbonModifiers & UInt32(optionKey)) != 0 { parts += "⌥" }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { parts += "⇧" }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { parts += "⌘" }
        parts += Self.keyCodeName(keyCode)
        return parts
    }

    public static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mods: UInt32 = 0
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        return mods
    }

    public func matches(event: NSEvent) -> Bool {
        guard isEnabled else { return false }
        let relevant = event.modifierFlags.intersection([.command, .shift, .option, .control])
        return UInt32(event.keyCode) == keyCode && Self.carbonModifiers(from: relevant) == carbonModifiers
    }

    public static func keyCodeName(_ code: UInt32) -> String {
        switch Int(code) {
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_Space: return "Space"
        case kVK_Tab: return "Tab"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Grave: return "`"
        default: return "Key\(code)"
        }
    }
}

// MARK: - Serializable File-Backed Config Payload (~/.gecko/config.json)

public struct GeckoConfigPayload: Codable {
    // 1. 常规 (General)
    public var displayLanguage: AppDisplayLanguage = .zhHans
    public var launchAtLogin: Bool = false
    public var autoBackup: Bool = true
    public var enhancedTrayMenu: Bool = false
    public var enableLongScreenshot: Bool = true
    public var enableVideoRecording: Bool = true
    public var enableOCR: Bool = true
    public var logLevel: GeckoLogLevel = .normal

    // 2. 界面 (Interface: 常规 + 放大镜)
    public var uiFontName: String = "SF Pro"
    public var uiFontSize: Double = 13
    public var themeColorHex: String = "#18A0FB"
    public var colorFormat: ColorDisplayFormat = .rgb
    public var hideHexHash: Bool = false
    public var hexUppercase: Bool = false
    public var magnifierColorSpace: MagnifierColorSpaceOption = .sRGB
    public var magnifierShowTips: Bool = true

    // 3. 截屏 (Snip: 显示 + 行为 + 按键)
    public var borderWidth: Int = 2
    public var maskColorHex: String = "#000000"
    public var maskOpacity: Double = 0.45
    public var showAnchors: Bool = true
    public var anchorBorderColorHex: String = "#FFFFFF"
    public var magnifierShowMask: Bool = true
    public var magnifierShowBorder: Bool = true
    public var magnifierShowAnchors: Bool = false
    public var showFullScreenCrosshair: Bool = false
    public var disableAuxiliaryLines: Bool = false
    public var showShortcutHints: Bool = true

    public var autoDetectWindows: Bool = true
    public var hide1x1Hint: Bool = true
    public var autoDetectUIElements: Bool = true
    public var captureCursor: Bool = false
    public var completelyDisableCursor: Bool = false
    public var hidePinsDuringSnip: Bool = false
    public var maxHistoryRegions: Int = 8
    public var loopHistoryRegions: Bool = false
    public var maxHistoryRecords: Int = 20
    public var soundFilePath: String = SoundPlayer.defaultSoundPath
    public var playSoundOnCopy: Bool = false
    public var playSoundOnQuickSave: Bool = false

    public var disableSnipScrollWheel: Bool = false
    public var confirmOnEscSnip: Bool = false
    public var ignoreSimulatedCopy: Bool = true
    public var snipDoubleClickAction: SnipQuickActionType = .copyToClipboard
    public var snipDoubleClickExit: Bool = true
    public var snipMiddleClickAction: SnipQuickActionType = .pinToScreen
    public var snipMiddleClickExit: Bool = true
    public var snipEnterKeyAction: SnipQuickActionType = .copyToClipboard
    public var snipEnterKeyExit: Bool = true

    // 4. 贴图 (Pin: 显示 + 行为 + 转换)
    public var pinWindowShadow: Bool = true
    public var pinDefaultOpacityPercent: Int = 100
    public var pinMaxWindowSize: Int = 12000
    public var pinThumbnailWidth: Int = 50
    public var pinThumbnailHeight: Int = 50

    public var pinUseSnipPosition: Bool = true
    public var pinZoomAtCursor: Bool = true
    public var pinSmoothScaling: Bool = true
    public var pinToAllSpaces: Bool = true
    public var thumbnailAcceptsReset: Bool = true
    public var translucentOnFlash: Bool = true
    public var flashOnGroupSwitch: Bool = true
    public var hideAllIfPinPressedDuringFlash: Bool = false
    public var keepOriginalOnDragDrop: Bool = false
    public var confirmCloseMultiplePins: Bool = true
    public var confirmDestroyMultiplePins: Bool = true
    public var flashOnNewPin: Bool = true
    public var activateOnNewPin: Bool = true
    public var recoverablePinCount: Int = 1

    public var enableTextToImagePin: Bool = true
    public var ignoreHTMLWhenConvertingText: Bool = false
    public var doNotConvertFilePathsToPin: Bool = true
    public var textPinPadding: Int = 10
    public var textPinMaxWidth: Int = 600
    public var textPinFontName: String = "SF Pro"
    public var textPinFontSize: Double = 13
    public var textPinBackgroundHex: String = "#FFFFFF"
    public var textPinTextColorHex: String = "#000000"

    // 5. 输出 (Output: 文件)
    public var outputImageQuality: Int = -1
    public var manualSavePattern: String = "Gecko_$yyyy-MM-dd_HH-mm-ss$.png"
    public var rememberLastImageExtension: Bool = true
    public var lastUsedImageExtension: String = "png"
    public var quickSaveShowNotification: Bool = true
    public var quickSavePathPattern: String = "~/Desktop/Gecko_$yyyy-MM-dd_HH-mm-ss$.png"
    public var autoSaveEnabled: Bool = false
    public var autoSavePathPattern: String = "~/Pictures/Gecko_$yyyy-MM-dd_HH-mm-ss$.png"

    // 6. 控制 (Control: 全局快捷键 + 应用内快捷键 + 鼠标)
    public var snipHotkey: HotkeyBinding = .defaultSnip
    public var snipAndCopyHotkey: HotkeyBinding = .defaultSnipAndCopy
    public var customSnipHotkey: HotkeyBinding = .defaultCustomSnip
    public var pinHotkey: HotkeyBinding = .defaultPin
    public var togglePinsHotkey: HotkeyBinding = .defaultTogglePins
    public var switchPinGroupHotkey: HotkeyBinding = .defaultSwitchPinGroup
    public var toggleClickThroughHotkey: HotkeyBinding = .defaultToggleClickThrough

    public var inAppPrintHotkey: HotkeyBinding = .defaultPrintInApp
    // Snipaste factory default: annotation tool switch shortcuts are unbound by default (customizable in Preferences -> Control -> In-App Shortcuts)
    public var toolRectangleHotkey: HotkeyBinding = .unbound
    public var toolEllipseHotkey: HotkeyBinding = .unbound
    public var toolLineHotkey: HotkeyBinding = .unbound
    public var toolArrowHotkey: HotkeyBinding = .unbound
    public var toolPencilHotkey: HotkeyBinding = .unbound
    public var toolMarkerHotkey: HotkeyBinding = .unbound
    public var toolMosaicHotkey: HotkeyBinding = .unbound
    public var toolTextHotkey: HotkeyBinding = .unbound
    public var toolCounterHotkey: HotkeyBinding = .unbound
    public var toolEraserHotkey: HotkeyBinding = .unbound

    public var mouseZoomPin: PinWheelBinding = PinWheelBinding(mod1: .none, mod2: .none, wheel: .mouseWheel, keyStep: .plusMinus)
    public var mouseOpacityPin: PinWheelBinding = PinWheelBinding(mod1: .command, mod2: .none, wheel: .mouseWheel, keyStep: .plusMinus)
    public var mouseClosePin: PinClickBinding = PinClickBinding(mod: .none, trigger: .leftDoubleClick)
    public var mouseResetPin: PinClickBinding = PinClickBinding(mod: .none, trigger: .middleClick)
    public var mouseQuickThumbnailPin: PinClickBinding = PinClickBinding(mod: .shift, trigger: .leftDoubleClick)
    public var mouseRegionThumbnailPin: PinClickBinding = PinClickBinding(mod: .none, trigger: .rightDrag)
    public var mouseCopyTextPin: PinClickBinding = PinClickBinding(mod: .shift, trigger: .rightClick)

    // 7. OCR 双引擎 (Swift Vision 脚本 + OpenAI 兼容大模型)
    public var ocrPrimaryEngine: OCREngineType = .systemVision
    public var ocrVisionLanguages: String = "zh-Hans,zh-Hant,en-US"
    public var ocrCustomVisionScriptPath: String = ""
    public var ocrAutoCopyResult: Bool = true
    public var ocrLLMBaseURL: String = "https://api.openai.com/v1"
    public var ocrLLMAPIKey: String = ""
    public var ocrLLMModel: String = "gpt-4o-mini"
    public var ocrLLMPrompt: String = "请准确识别图片中的所有文字，保持原有的段落、列表和换行排版结构，不要输出任何额外解释或前后缀。"

    // 8. 录屏与 GIF (PixPin 风格默认配置)
    public var recordingDefaultFPS: Int = 24
    public var recordingVideoQuality: RecordingQualityOption = .high
    public var recordingCountdownSeconds: Int = 0
    public var recordingShowCursor: Bool = true
    public var recordingShowClickHighlight: Bool = true
    public var recordingCaptureSystemAudio: Bool = false
    public var recordingCaptureMicrophone: Bool = false
    public var recordingDefaultExportFormat: RecordingExportFormat = .mp4
    public var recordingGIFDefaultFPS: Int = 15
    public var recordingGIFScalePercent: Int = 100
    public var recordingGIFShowProgressBar: Bool = false

    // 9. 文本翻译 (Swift TranslationSession 离线优先 + OpenAI 兼容大模型)
    public var translationPrimaryEngine: TranslationEngineType = .appleTranslation
    public var translationDefaultDirection: TranslationDirectionOption = .auto
    public var translationReuseOCRLLM: Bool = true
    public var translationLLMBaseURL: String = "https://api.openai.com/v1"
    public var translationLLMAPIKey: String = ""
    public var translationLLMModel: String = "gpt-4o-mini"
    public var translationLLMPrompt: String = "你是一个专业精准的翻译助手。请将用户输入的文本准确翻译为 {target_language}，保持原有的段落、列表、代码块和换行排版结构，只输出译文内容，不要输出任何额外解释或前后缀。"

    public init() {}
}

// MARK: - Observable AppPreferences

public final class AppPreferences: ObservableObject {
    public static let shared = AppPreferences()

    private let defaults: UserDefaults
    private static let configPathDefaultsKey = "gecko.configFilePath"

    public var onHotkeysChanged: (() -> Void)?
    public var onTrayMenuStyleChanged: (() -> Void)?

    @Published public var configFilePath: String {
        didSet {
            defaults.set(configFilePath, forKey: Self.configPathDefaultsKey)
            persistToDisk()
        }
    }

    @Published public var config: GeckoConfigPayload {
        willSet {
            L10n.currentLanguage = newValue.displayLanguage
        }
        didSet {
            L10n.currentLanguage = config.displayLanguage
            if oldValue.displayLanguage != config.displayLanguage {
                NotificationCenter.default.post(name: .geckoLanguageDidChange, object: nil)
            }
            if oldValue.logLevel != config.logLevel {
                GeckoLogger.shared.setLevel(config.logLevel)
                if config.logLevel == .verbose || config.logLevel == .debug {
                    let screensDesc = NSScreen.screens.map {
                        "\(Int($0.frame.width))x\(Int($0.frame.height))@\($0.backingScaleFactor)x"
                    }.joined(separator: ", ")
                    GeckoLogger.shared.log(
                        "诊断快照: displays=[\(screensDesc)], screenCapturePerm=\(PermissionsManager.hasScreenRecordingPermission), axPerm=\(PermissionsManager.hasAccessibilityPermission), config=\(configFilePath)",
                        level: .verbose,
                        category: "Diag"
                    )
                }
            } else {
                GeckoLogger.shared.log("偏好配置已更新并落盘 (\(configFilePath))", level: .debug, category: "Config")
            }
            persistToDisk()
        }
    }

    public init(defaults: UserDefaults = .standard, customConfigURL: URL? = nil) {
        self.defaults = defaults
        let defaultConfigPath = customConfigURL.map { PathFormatter.abbreviateWithTilde($0.path) }
            ?? "~/.gecko/config.yaml"
        var rawSavedPath = customConfigURL?.path
            ?? defaults.string(forKey: Self.configPathDefaultsKey)
            ?? defaultConfigPath

        // Automatically migrate legacy `~/.gecko/config.json` path to `~/.gecko/config.yaml`!
        var legacyJSONPathToMigrate: String?
        if customConfigURL == nil && rawSavedPath.lowercased().hasSuffix(".json") {
            legacyJSONPathToMigrate = PathFormatter.expandTilde(rawSavedPath)
            rawSavedPath = String(rawSavedPath.dropLast(5)) + ".yaml"
            defaults.set(PathFormatter.abbreviateWithTilde(rawSavedPath), forKey: Self.configPathDefaultsKey)
        } else if customConfigURL == nil {
            let defaultLegacyJSON = PathFormatter.expandTilde("~/.gecko/config.json")
            if FileManager.default.fileExists(atPath: defaultLegacyJSON) {
                legacyJSONPathToMigrate = defaultLegacyJSON
            }
        }

        let savedPath = customConfigURL != nil ? rawSavedPath : PathFormatter.abbreviateWithTilde(rawSavedPath)
        self.configFilePath = savedPath

        let expanded = PathFormatter.expandTilde(savedPath)
        if let text = try? String(contentsOf: URL(fileURLWithPath: expanded), encoding: .utf8),
           var decoded = GeckoYAMLCodec.decode(text) {
            Self.normalizePaths(&decoded)
            self.config = decoded
        } else if let legacyJSON = legacyJSONPathToMigrate,
                  let legacyText = try? String(contentsOf: URL(fileURLWithPath: legacyJSON), encoding: .utf8),
                  var migrated = GeckoYAMLCodec.decode(legacyText) {
            Self.normalizePaths(&migrated)
            self.config = migrated
            Self.writePayload(self.config, toPath: expanded)
            try? FileManager.default.removeItem(atPath: legacyJSON)
        } else {
            self.config = GeckoConfigPayload()
            Self.writePayload(self.config, toPath: expanded)
            if let legacyJSON = legacyJSONPathToMigrate {
                try? FileManager.default.removeItem(atPath: legacyJSON)
            }
        }
        L10n.currentLanguage = self.config.displayLanguage
        GeckoLogger.shared.currentLevel = self.config.logLevel
    }

    private static func normalizePaths(_ decoded: inout GeckoConfigPayload) {
        decoded.quickSavePathPattern = PathFormatter.abbreviateWithTilde(decoded.quickSavePathPattern)
        decoded.autoSavePathPattern = PathFormatter.abbreviateWithTilde(decoded.autoSavePathPattern)
        decoded.soundFilePath = PathFormatter.abbreviateWithTilde(decoded.soundFilePath)
        if !decoded.ocrCustomVisionScriptPath.isEmpty {
            decoded.ocrCustomVisionScriptPath = PathFormatter.abbreviateWithTilde(decoded.ocrCustomVisionScriptPath)
        }
    }

    public var resolvedConfigURL: URL {
        URL(fileURLWithPath: (configFilePath as NSString).expandingTildeInPath)
    }

    public func persistToDisk() {
        Self.writePayload(config, toPath: resolvedConfigURL.path)
    }

    private static func writePayload(_ payload: GeckoConfigPayload, toPath path: String) {
        let url = URL(fileURLWithPath: path)
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let yaml = GeckoYAMLCodec.encode(payload)
        try? yaml.write(to: url, atomically: true, encoding: .utf8)
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        config.launchAtLogin = enabled
        guard Bundle.main.bundleIdentifier != nil else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            GeckoLogger.shared.log("LaunchAtLogin toggle failed: \(error.localizedDescription)", level: .normal)
        }
    }

    public func notifyHotkeysChanged() {
        persistToDisk()
        onHotkeysChanged?()
    }

    // MARK: - Convenience Computed Properties (Used Across Snip / Pin / OCR)

    public var themeColor: NSColor {
        NSColor.fromHex(config.themeColorHex) ?? NSColor(srgbRed: 0.094, green: 0.627, blue: 0.984, alpha: 1.0)
    }

    public var maskNSColor: NSColor {
        let base = NSColor.fromHex(config.maskColorHex) ?? .black
        return base.withAlphaComponent(CGFloat(max(0.0, min(0.95, config.maskOpacity))))
    }

    public var anchorBorderColor: NSColor {
        NSColor.fromHex(config.anchorBorderColorHex) ?? .white
    }

    /// Resolves the user-configured UI font (`界面 -> 常规 -> 界面字体`) for AppKit HUDs, badges, and editors.
    public func uiNSFont(scale: CGFloat = 1.0, weight: NSFont.Weight = .regular, monospacedDigits: Bool = false) -> NSFont {
        let sz = max(9.5, min(22.0, CGFloat(config.uiFontSize) * scale))
        let rawName = config.uiFontName.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: NSFont
        if rawName.isEmpty || rawName == "SF Pro" || rawName == ".AppleSystemUIFont" {
            base = monospacedDigits
                ? NSFont.monospacedDigitSystemFont(ofSize: sz, weight: weight)
                : NSFont.systemFont(ofSize: sz, weight: weight)
        } else {
            base = NSFont(name: rawName, size: sz) ?? NSFont.systemFont(ofSize: sz, weight: weight)
        }
        return base
    }

    public func hotkey(for tool: AnnotationToolType) -> HotkeyBinding {
        switch tool {
        case .rectangle: return config.toolRectangleHotkey
        case .ellipse:   return config.toolEllipseHotkey
        case .line:      return config.toolLineHotkey
        case .arrow:     return config.toolArrowHotkey
        case .pencil:    return config.toolPencilHotkey
        case .marker:    return config.toolMarkerHotkey
        case .mosaic:    return config.toolMosaicHotkey
        case .text:      return config.toolTextHotkey
        case .counter:   return config.toolCounterHotkey
        case .eraser:    return config.toolEraserHotkey
        }
    }

    public func matchedAnnotationTool(for event: NSEvent) -> AnnotationToolType? {
        for tool in AnnotationToolType.allCases {
            if hotkey(for: tool).matches(event: event) {
                return tool
            }
        }
        return nil
    }

    public var colorFormat: ColorDisplayFormat {
        get { config.colorFormat }
        set { config.colorFormat = newValue }
    }

    public var ocrPrimaryEngine: OCREngineType {
        get { config.ocrPrimaryEngine }
        set { config.ocrPrimaryEngine = newValue }
    }
    public var ocrVisionLanguages: String {
        get { config.ocrVisionLanguages }
        set { config.ocrVisionLanguages = newValue }
    }
    public var ocrCustomVisionScriptPath: String {
        get { config.ocrCustomVisionScriptPath }
        set { config.ocrCustomVisionScriptPath = newValue }
    }
    public var ocrAutoCopyResult: Bool {
        get { config.ocrAutoCopyResult }
        set { config.ocrAutoCopyResult = newValue }
    }
    public var ocrLLMBaseURL: String {
        get { config.ocrLLMBaseURL }
        set { config.ocrLLMBaseURL = newValue }
    }
    public var ocrLLMAPIKey: String {
        get { config.ocrLLMAPIKey }
        set { config.ocrLLMAPIKey = newValue }
    }
    public var ocrLLMModel: String {
        get { config.ocrLLMModel }
        set { config.ocrLLMModel = newValue }
    }
    public var ocrLLMPrompt: String {
        get { config.ocrLLMPrompt }
        set { config.ocrLLMPrompt = newValue }
    }

    /// Returns `true` when `rawURL` targets a loopback or private LAN host (e.g. Ollama / LM Studio / vLLM on `localhost`, `127.0.0.1`, `::1`, `.local`, `192.168.*`, `10.*`, `172.16-31.*`),
    /// where API keys are optional and system HTTP/PAC proxies should be bypassed.
    public static func isLocalOrLANEndpoint(_ rawURL: String) -> Bool {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let host = url.host?.lowercased() else {
            return false
        }
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "[::1]" || host == "0.0.0.0" || host.hasSuffix(".local") {
            return true
        }
        if host.hasPrefix("10.") || host.hasPrefix("192.168.") {
            return true
        }
        if host.hasPrefix("172.") {
            let parts = host.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) {
                return true
            }
        }
        return false
    }

    public var isLLMConfigured: Bool {
        let base = config.ocrLLMBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = config.ocrLLMAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = config.ocrLLMModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty && !model.isEmpty else { return false }
        return !key.isEmpty || Self.isLocalOrLANEndpoint(base)
    }

    public var effectiveTranslationLLMConfig: OpenAICompatibleTranslationConfig {
        if config.translationReuseOCRLLM {
            return OpenAICompatibleTranslationConfig(
                baseURL: config.ocrLLMBaseURL,
                apiKey: config.ocrLLMAPIKey,
                model: config.ocrLLMModel,
                promptTemplate: config.translationLLMPrompt
            )
        }
        return OpenAICompatibleTranslationConfig(
            baseURL: config.translationLLMBaseURL,
            apiKey: config.translationLLMAPIKey,
            model: config.translationLLMModel,
            promptTemplate: config.translationLLMPrompt
        )
    }

    public func formatPixelColor(_ rgb: PixelRGB) -> String {
        switch config.colorFormat {
        case .rgb:
            return rgb.rgbString
        case .hex:
            let rawHex = String(format: "%02x%02x%02x", rgb.r, rgb.g, rgb.b)
            let cased = config.hexUppercase ? rawHex.uppercased() : rawHex.lowercased()
            return config.hideHexHash ? cased : "#\(cased)"
        }
    }

    // MARK: - Per-Tab Restore Defaults (恢复默认)

    public func resetGeneralDefaults() {
        let d = GeckoConfigPayload()
        config.displayLanguage = d.displayLanguage
        config.launchAtLogin = d.launchAtLogin
        config.autoBackup = d.autoBackup
        config.enhancedTrayMenu = d.enhancedTrayMenu
        config.enableLongScreenshot = d.enableLongScreenshot
        config.enableVideoRecording = d.enableVideoRecording
        config.enableOCR = d.enableOCR
        config.logLevel = d.logLevel
        onTrayMenuStyleChanged?()
    }

    public func resetInterfaceDefaults() {
        let d = GeckoConfigPayload()
        config.uiFontName = d.uiFontName
        config.uiFontSize = d.uiFontSize
        config.themeColorHex = d.themeColorHex
        config.colorFormat = d.colorFormat
        config.hideHexHash = d.hideHexHash
        config.hexUppercase = d.hexUppercase
        config.magnifierColorSpace = d.magnifierColorSpace
        config.magnifierShowTips = d.magnifierShowTips
    }

    public func resetSnipDefaults() {
        let d = GeckoConfigPayload()
        config.borderWidth = d.borderWidth
        config.maskColorHex = d.maskColorHex
        config.maskOpacity = d.maskOpacity
        config.showAnchors = d.showAnchors
        config.anchorBorderColorHex = d.anchorBorderColorHex
        config.magnifierShowMask = d.magnifierShowMask
        config.magnifierShowBorder = d.magnifierShowBorder
        config.magnifierShowAnchors = d.magnifierShowAnchors
        config.showFullScreenCrosshair = d.showFullScreenCrosshair
        config.disableAuxiliaryLines = d.disableAuxiliaryLines
        config.showShortcutHints = d.showShortcutHints

        config.autoDetectWindows = d.autoDetectWindows
        config.hide1x1Hint = d.hide1x1Hint
        config.enableLongScreenshot = d.enableLongScreenshot
        config.autoDetectUIElements = d.autoDetectUIElements
        config.captureCursor = d.captureCursor
        config.completelyDisableCursor = d.completelyDisableCursor
        config.hidePinsDuringSnip = d.hidePinsDuringSnip
        config.maxHistoryRegions = d.maxHistoryRegions
        config.loopHistoryRegions = d.loopHistoryRegions
        config.maxHistoryRecords = d.maxHistoryRecords
        config.soundFilePath = d.soundFilePath
        config.playSoundOnCopy = d.playSoundOnCopy
        config.playSoundOnQuickSave = d.playSoundOnQuickSave

        config.disableSnipScrollWheel = d.disableSnipScrollWheel
        config.confirmOnEscSnip = d.confirmOnEscSnip
        config.ignoreSimulatedCopy = d.ignoreSimulatedCopy
        config.snipDoubleClickAction = d.snipDoubleClickAction
        config.snipDoubleClickExit = d.snipDoubleClickExit
        config.snipMiddleClickAction = d.snipMiddleClickAction
        config.snipMiddleClickExit = d.snipMiddleClickExit
        config.snipEnterKeyAction = d.snipEnterKeyAction
        config.snipEnterKeyExit = d.snipEnterKeyExit
    }

    public func resetPinDefaults() {
        let d = GeckoConfigPayload()
        config.pinWindowShadow = d.pinWindowShadow
        config.pinDefaultOpacityPercent = d.pinDefaultOpacityPercent
        config.pinMaxWindowSize = d.pinMaxWindowSize
        config.pinThumbnailWidth = d.pinThumbnailWidth
        config.pinThumbnailHeight = d.pinThumbnailHeight
        config.pinUseSnipPosition = d.pinUseSnipPosition
        config.pinZoomAtCursor = d.pinZoomAtCursor
        config.pinSmoothScaling = d.pinSmoothScaling
        config.pinToAllSpaces = d.pinToAllSpaces
        config.hidePinsDuringSnip = d.hidePinsDuringSnip
        config.thumbnailAcceptsReset = d.thumbnailAcceptsReset
        config.translucentOnFlash = d.translucentOnFlash
        config.flashOnGroupSwitch = d.flashOnGroupSwitch
        config.hideAllIfPinPressedDuringFlash = d.hideAllIfPinPressedDuringFlash
        config.keepOriginalOnDragDrop = d.keepOriginalOnDragDrop
        config.confirmCloseMultiplePins = d.confirmCloseMultiplePins
        config.confirmDestroyMultiplePins = d.confirmDestroyMultiplePins
        config.flashOnNewPin = d.flashOnNewPin
        config.activateOnNewPin = d.activateOnNewPin
        config.recoverablePinCount = d.recoverablePinCount
        config.enableTextToImagePin = d.enableTextToImagePin
        config.ignoreHTMLWhenConvertingText = d.ignoreHTMLWhenConvertingText
        config.doNotConvertFilePathsToPin = d.doNotConvertFilePathsToPin
        config.textPinPadding = d.textPinPadding
        config.textPinMaxWidth = d.textPinMaxWidth
        config.textPinFontName = d.textPinFontName
        config.textPinFontSize = d.textPinFontSize
        config.textPinBackgroundHex = d.textPinBackgroundHex
        config.textPinTextColorHex = d.textPinTextColorHex
    }

    public func resetOutputDefaults() {
        let d = GeckoConfigPayload()
        config.outputImageQuality = d.outputImageQuality
        config.manualSavePattern = d.manualSavePattern
        config.rememberLastImageExtension = d.rememberLastImageExtension
        config.quickSaveShowNotification = d.quickSaveShowNotification
        config.quickSavePathPattern = d.quickSavePathPattern
        config.autoSaveEnabled = d.autoSaveEnabled
        config.autoSavePathPattern = d.autoSavePathPattern
    }

    public func resetControlDefaults() {
        let d = GeckoConfigPayload()
        config.snipHotkey = d.snipHotkey
        config.snipAndCopyHotkey = d.snipAndCopyHotkey
        config.customSnipHotkey = d.customSnipHotkey
        config.pinHotkey = d.pinHotkey
        config.togglePinsHotkey = d.togglePinsHotkey
        config.switchPinGroupHotkey = d.switchPinGroupHotkey
        config.toggleClickThroughHotkey = d.toggleClickThroughHotkey
        config.inAppPrintHotkey = d.inAppPrintHotkey
        config.toolRectangleHotkey = d.toolRectangleHotkey
        config.toolEllipseHotkey = d.toolEllipseHotkey
        config.toolLineHotkey = d.toolLineHotkey
        config.toolArrowHotkey = d.toolArrowHotkey
        config.toolPencilHotkey = d.toolPencilHotkey
        config.toolMarkerHotkey = d.toolMarkerHotkey
        config.toolMosaicHotkey = d.toolMosaicHotkey
        config.toolTextHotkey = d.toolTextHotkey
        config.toolCounterHotkey = d.toolCounterHotkey
        config.toolEraserHotkey = d.toolEraserHotkey
        config.mouseZoomPin = d.mouseZoomPin
        config.mouseOpacityPin = d.mouseOpacityPin
        config.mouseClosePin = d.mouseClosePin
        config.mouseResetPin = d.mouseResetPin
        config.mouseQuickThumbnailPin = d.mouseQuickThumbnailPin
        config.mouseRegionThumbnailPin = d.mouseRegionThumbnailPin
        config.mouseCopyTextPin = d.mouseCopyTextPin
        notifyHotkeysChanged()
    }

    public func resetOCRDefaults() {
        let d = GeckoConfigPayload()
        config.enableOCR = d.enableOCR
        config.ocrPrimaryEngine = d.ocrPrimaryEngine
        config.ocrVisionLanguages = d.ocrVisionLanguages
        config.ocrCustomVisionScriptPath = d.ocrCustomVisionScriptPath
        config.ocrAutoCopyResult = d.ocrAutoCopyResult
        config.ocrLLMBaseURL = d.ocrLLMBaseURL
        config.ocrLLMModel = d.ocrLLMModel
        config.ocrLLMPrompt = d.ocrLLMPrompt
        config.translationPrimaryEngine = d.translationPrimaryEngine
        config.translationDefaultDirection = d.translationDefaultDirection
        config.translationReuseOCRLLM = d.translationReuseOCRLLM
        config.translationLLMBaseURL = d.translationLLMBaseURL
        config.translationLLMModel = d.translationLLMModel
        config.translationLLMPrompt = d.translationLLMPrompt
    }

    public func resetRecordingDefaults() {
        let d = GeckoConfigPayload()
        config.enableVideoRecording = d.enableVideoRecording
        config.recordingDefaultFPS = d.recordingDefaultFPS
        config.recordingVideoQuality = d.recordingVideoQuality
        config.recordingCountdownSeconds = d.recordingCountdownSeconds
        config.recordingShowCursor = d.recordingShowCursor
        config.recordingShowClickHighlight = d.recordingShowClickHighlight
        config.recordingCaptureSystemAudio = d.recordingCaptureSystemAudio
        config.recordingCaptureMicrophone = d.recordingCaptureMicrophone
        config.recordingDefaultExportFormat = d.recordingDefaultExportFormat
        config.recordingGIFDefaultFPS = d.recordingGIFDefaultFPS
        config.recordingGIFScalePercent = d.recordingGIFScalePercent
        config.recordingGIFShowProgressBar = d.recordingGIFShowProgressBar
    }
}

public extension NSColor {
    static func fromHex(_ hex: String) -> NSColor? {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let val = UInt64(cleaned, radix: 16) else { return nil }
        let r = CGFloat((val >> 16) & 0xFF) / 255.0
        let g = CGFloat((val >> 8) & 0xFF) / 255.0
        let b = CGFloat(val & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
    }

    var hexString: String {
        let converted = usingColorSpace(.sRGB) ?? self
        let r = Int(round(converted.redComponent * 255))
        let g = Int(round(converted.greenComponent * 255))
        let b = Int(round(converted.blueComponent * 255))
        return String(format: "#%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }
}
