import Carbon
import Foundation

// MARK: - Human-Readable YAML Hotkey String Conversion

public extension HotkeyBinding {
    /// Human-readable YAML shortcut representation, e.g. `"F1"`, `"Cmd+F1"`, `"Ctrl+Cmd+A"`, or `""` when unbound.
    var yamlString: String {
        guard isEnabled else { return "" }
        var parts: [String] = []
        if (carbonModifiers & UInt32(controlKey)) != 0 { parts.append("Ctrl") }
        if (carbonModifiers & UInt32(optionKey)) != 0 { parts.append("Opt") }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { parts.append("Shift") }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { parts.append("Cmd") }
        parts.append(Self.keyCodeName(keyCode))
        return parts.joined(separator: "+")
    }

    /// Parses human-readable shortcut strings such as `"F1"`, `"Cmd+F1"`, `"Ctrl+Cmd+A"`, `"⌃⌘A"`, or `""` (unbound).
    static func fromYAMLString(_ raw: String) -> HotkeyBinding? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || text.lowercased() == "none" || text.lowercased() == "disabled" || text.lowercased() == "null" || text == "~" {
            return .unbound
        }

        var mods: UInt32 = 0
        // Support compact macOS symbols (`⌃⌥⇧⌘F1`) as well as `+` separated tokens (`Ctrl+Cmd+A`)
        if text.contains("⌃") { mods |= UInt32(controlKey); text = text.replacingOccurrences(of: "⌃", with: "") }
        if text.contains("⌥") { mods |= UInt32(optionKey); text = text.replacingOccurrences(of: "⌥", with: "") }
        if text.contains("⇧") { mods |= UInt32(shiftKey); text = text.replacingOccurrences(of: "⇧", with: "") }
        if text.contains("⌘") { mods |= UInt32(cmdKey); text = text.replacingOccurrences(of: "⌘", with: "") }

        let tokens = text
            .split(separator: "+", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        guard !tokens.isEmpty else { return .unbound }

        var keyToken: String?
        for token in tokens {
            switch token.lowercased() {
            case "ctrl", "control":
                mods |= UInt32(controlKey)
            case "opt", "option", "alt":
                mods |= UInt32(optionKey)
            case "shift":
                mods |= UInt32(shiftKey)
            case "cmd", "command", "super", "meta":
                mods |= UInt32(cmdKey)
            default:
                keyToken = token
            }
        }

        guard let finalKey = keyToken, let code = Self.keyCode(fromName: finalKey) else {
            return nil
        }
        return HotkeyBinding(keyCode: code, carbonModifiers: mods, isEnabled: true)
    }

    static func keyCode(fromName rawName: String) -> UInt32? {
        let upper = rawName.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch upper {
        case "F1": return UInt32(kVK_F1)
        case "F2": return UInt32(kVK_F2)
        case "F3": return UInt32(kVK_F3)
        case "F4": return UInt32(kVK_F4)
        case "F5": return UInt32(kVK_F5)
        case "F6": return UInt32(kVK_F6)
        case "F7": return UInt32(kVK_F7)
        case "F8": return UInt32(kVK_F8)
        case "F9": return UInt32(kVK_F9)
        case "F10": return UInt32(kVK_F10)
        case "F11": return UInt32(kVK_F11)
        case "F12": return UInt32(kVK_F12)
        case "A": return UInt32(kVK_ANSI_A)
        case "B": return UInt32(kVK_ANSI_B)
        case "C": return UInt32(kVK_ANSI_C)
        case "D": return UInt32(kVK_ANSI_D)
        case "E": return UInt32(kVK_ANSI_E)
        case "F": return UInt32(kVK_ANSI_F)
        case "G": return UInt32(kVK_ANSI_G)
        case "H": return UInt32(kVK_ANSI_H)
        case "I": return UInt32(kVK_ANSI_I)
        case "J": return UInt32(kVK_ANSI_J)
        case "K": return UInt32(kVK_ANSI_K)
        case "L": return UInt32(kVK_ANSI_L)
        case "M": return UInt32(kVK_ANSI_M)
        case "N": return UInt32(kVK_ANSI_N)
        case "O": return UInt32(kVK_ANSI_O)
        case "P": return UInt32(kVK_ANSI_P)
        case "Q": return UInt32(kVK_ANSI_Q)
        case "R": return UInt32(kVK_ANSI_R)
        case "S": return UInt32(kVK_ANSI_S)
        case "T": return UInt32(kVK_ANSI_T)
        case "U": return UInt32(kVK_ANSI_U)
        case "V": return UInt32(kVK_ANSI_V)
        case "W": return UInt32(kVK_ANSI_W)
        case "X": return UInt32(kVK_ANSI_X)
        case "Y": return UInt32(kVK_ANSI_Y)
        case "Z": return UInt32(kVK_ANSI_Z)
        case "0": return UInt32(kVK_ANSI_0)
        case "1": return UInt32(kVK_ANSI_1)
        case "2": return UInt32(kVK_ANSI_2)
        case "3": return UInt32(kVK_ANSI_3)
        case "4": return UInt32(kVK_ANSI_4)
        case "5": return UInt32(kVK_ANSI_5)
        case "6": return UInt32(kVK_ANSI_6)
        case "7": return UInt32(kVK_ANSI_7)
        case "8": return UInt32(kVK_ANSI_8)
        case "9": return UInt32(kVK_ANSI_9)
        case "SPACE": return UInt32(kVK_Space)
        case "TAB": return UInt32(kVK_Tab)
        case ",", "COMMA": return UInt32(kVK_ANSI_Comma)
        case ".", "PERIOD": return UInt32(kVK_ANSI_Period)
        case "/", "SLASH": return UInt32(kVK_ANSI_Slash)
        case "-", "MINUS": return UInt32(kVK_ANSI_Minus)
        case "=", "EQUAL": return UInt32(kVK_ANSI_Equal)
        case "[", "LEFTBRACKET": return UInt32(kVK_ANSI_LeftBracket)
        case "]", "RIGHTBRACKET": return UInt32(kVK_ANSI_RightBracket)
        case "`", "GRAVE": return UInt32(kVK_ANSI_Grave)
        default:
            if upper.hasPrefix("KEY"), let num = UInt32(upper.dropFirst(3)) {
                return num
            }
            return nil
        }
    }
}

// MARK: - Annotated YAML Serializer & Parser (`~/.gecko/config.yaml`)

public enum GeckoYAMLCodec {
    /// Serializes `GeckoConfigPayload` into a clean, richly documented YAML 1.2 file where every field
    /// and every enum's valid values are explained via `#` comments.
    public static func encode(_ c: GeckoConfigPayload) -> String {
        var out: [String] = []

        func line(_ s: String = "") { out.append(s) }
        func q(_ s: String) -> String { escapeYAMLString(s) }
        func f(_ v: Double) -> String {
            if v.rounded() == v {
                return String(format: "%.1f", v)
            }
            return String(format: "%.2f", v)
        }
        func wheelBlock(_ name: String, comment: String, b: PinWheelBinding) {
            line("# \(comment)")
            line("\(name):")
            line("  mod1: \(q(b.mod1.rawValue))")
            line("  mod2: \(q(b.mod2.rawValue))")
            line("  wheel: \(q(b.wheel.rawValue))")
            line("  keyStep: \(q(b.keyStep.rawValue))")
        }
        func clickBlock(_ name: String, comment: String, b: PinClickBinding) {
            line("# \(comment)")
            line("\(name):")
            line("  mod: \(q(b.mod.rawValue))")
            line("  trigger: \(q(b.trigger.rawValue))")
        }

        line("# =============================================================================")
        line("# Gecko 配置文件 (YAML 格式)")
        line("# 修改本文件后重启应用，或在「首选项」面板调整（面板操作会自动同步更新本文件并保留全部注释）")
        line("# =============================================================================")
        line("")

        // 1. 常规设置
        line("# ==================== 1. 常规设置 (General) ====================")
        line("")
        line("# 界面显示语言")
        line("# 可选值:")
        line("#   - \"zh-Hans\" : 简体中文")
        line("#   - \"en\"      : English")
        line("displayLanguage: \(q(c.displayLanguage.rawValue))")
        line("")
        line("# 是否随 macOS 登录自动启动 (true / false)")
        line("launchAtLogin: \(c.launchAtLogin)")
        line("")
        line("# 自动备份屏幕贴图：退出或重启应用时自动保存并恢复桌面上的所有悬浮贴图 (true / false)")
        line("autoBackup: \(c.autoBackup)")
        line("")
        line("# 增强版状态栏托盘菜单：在顶层菜单额外展开「截屏并自动复制 / 自定义截屏 / 隐藏或显示所有贴图 / 切换贴图组」 (true / false)")
        line("enhancedTrayMenu: \(c.enhancedTrayMenu)")
        line("")
        line("# 扩展功能模块开关：是否启用滚动长截图 (L)、视频与 GIF 录制 (G)、文字识别与翻译 (OCR / ⌘O) (关闭后将从工具栏与菜单中隐藏)")
        line("enableLongScreenshot: \(c.enableLongScreenshot)")
        line("enableVideoRecording: \(c.enableVideoRecording)")
        line("enableOCR: \(c.enableOCR)")
        line("")
        line("# 运行日志级别 (日志文件位于 ~/.gecko/gecko.log)")
        line("# 可选值:")
        line("#   - \"off\"     : 关闭日志")
        line("#   - \"normal\"  : 普通 (记录启动、关键截图/贴图/录屏/OCR 结果与错误)")
        line("#   - \"verbose\" : 详细 (额外记录屏幕诊断快照、多屏采集耗时、热键注册状态)")
        line("#   - \"debug\"   : 调试 (完整追踪工具切换、配置变更及高频交互细节)")
        line("logLevel: \(q(c.logLevel.rawValue))")
        line("")

        // 2. 界面与放大镜
        line("# ==================== 2. 界面与放大镜 (UI & Magnifier) ====================")
        line("")
        line("# 界面显示字体名称与字号")
        line("uiFontName: \(q(c.uiFontName))")
        line("uiFontSize: \(f(c.uiFontSize))")
        line("")
        line("# 选区边框、锚点与界面主题色 (#RRGGBB 十六进制颜色)")
        line("themeColorHex: \(q(c.themeColorHex))")
        line("")
        line("# 截屏放大镜默认颜色显示格式 (截屏时可按 Shift 实时切换，按 C 复制色值)")
        line("# 可选值:")
        line("#   - \"RGB\" : 十进制 RGB 格式，例如 24, 160, 251")
        line("#   - \"HEX\" : 十六进制颜色格式，例如 #18a0fb")
        line("colorFormat: \(q(c.colorFormat.rawValue))")
        line("")
        line("# 复制或显示 HEX 颜色值时是否隐藏前导 '#' 号 (true / false)")
        line("hideHexHash: \(c.hideHexHash)")
        line("")
        line("# HEX 颜色值字母是否使用大写，如 #18A0FB (true / false)")
        line("hexUppercase: \(c.hexUppercase)")
        line("")
        line("# 放大镜像素取色色彩空间")
        line("# 可选值:")
        line("#   - \"sRGB\"    : 标准 sRGB 色彩空间 (网页与跨端开发推荐)")
        line("#   - \"Display\" : 显示器原生色彩空间 (Display P3 等)")
        line("magnifierColorSpace: \(q(c.magnifierColorSpace.rawValue))")
        line("")
        line("# 是否在放大镜底部显示快捷键操作提示 (true / false)")
        line("magnifierShowTips: \(c.magnifierShowTips)")
        line("")

        // 3. 截屏设置
        line("# ==================== 3. 截屏设置 (Snip) ====================")
        line("")
        line("# 截屏选框边框线宽 (像素，取值范围: 1 ~ 12)")
        line("borderWidth: \(c.borderWidth)")
        line("")
        line("# 选区外部暗色遮罩颜色 (#RRGGBB) 与不透明度 (取值范围: 0.0 ~ 0.90)")
        line("maskColorHex: \(q(c.maskColorHex))")
        line("maskOpacity: \(f(c.maskOpacity))")
        line("")
        line("# 是否显示选框四周 8 方向圆形控制手柄锚点及锚点描边色")
        line("showAnchors: \(c.showAnchors)")
        line("anchorBorderColorHex: \(q(c.anchorBorderColorHex))")
        line("")
        line("# 放大镜网格内部是否叠加显示选区遮罩、选框边框与锚点")
        line("magnifierShowMask: \(c.magnifierShowMask)")
        line("magnifierShowBorder: \(c.magnifierShowBorder)")
        line("magnifierShowAnchors: \(c.magnifierShowAnchors)")
        line("")
        line("# 探测阶段显示全屏十字准星线 / 拖拽选区时禁用三分中心辅助虚线 / 显示快捷键提示")
        line("showFullScreenCrosshair: \(c.showFullScreenCrosshair)")
        line("disableAuxiliaryLines: \(c.disableAuxiliaryLines)")
        line("showShortcutHints: \(c.showShortcutHints)")
        line("")
        line("# 自动检测鼠标下方的窗口边界 / 隐藏 1x1 像素提示 / 自动检测窗口内按钮等 UI 子元素 (需辅助功能权限)")
        line("autoDetectWindows: \(c.autoDetectWindows)")
        line("hide1x1Hint: \(c.hide1x1Hint)")
        line("autoDetectUIElements: \(c.autoDetectUIElements)")
        line("")
        line("# 截屏画面中是否包含鼠标指针 / 截屏期间是否完全隐藏鼠标光标 / 截屏时是否自动隐藏桌面上的悬浮贴图 (默认 false 不隐藏)")
        line("captureCursor: \(c.captureCursor)")
        line("completelyDisableCursor: \(c.completelyDisableCursor)")
        line("hidePinsDuringSnip: \(c.hidePinsDuringSnip)")
        line("")
        line("# 最大历史截屏选区数量 (1 ~ 30)、是否循环切换，以及最大可回溯截屏记录数 (截屏态按 , / . 回溯，0 ~ 50)")
        line("maxHistoryRegions: \(c.maxHistoryRegions)")
        line("loopHistoryRegions: \(c.loopHistoryRegions)")
        line("maxHistoryRecords: \(c.maxHistoryRecords)")
        line("")
        line("# 截屏完成提示音效文件路径 (支持 ~ 家目录缩写) 及触发时机")
        line("soundFilePath: \(q(PathFormatter.abbreviateWithTilde(c.soundFilePath)))")
        line("playSoundOnCopy: \(c.playSoundOnCopy)")
        line("playSoundOnQuickSave: \(c.playSoundOnQuickSave)")
        line("")
        line("# 禁用截屏态鼠标滚轮缩放层级或画笔粗细 / 按 Esc 退出含标注的截屏时弹出确认框 / 忽略外部模拟复制指令")
        line("disableSnipScrollWheel: \(c.disableSnipScrollWheel)")
        line("confirmOnEscSnip: \(c.confirmOnEscSnip)")
        line("ignoreSimulatedCopy: \(c.ignoreSimulatedCopy)")
        line("")
        line("# 截屏选区内快捷触发动作 (左键双击 / 中键单击 / 回车键) 及执行后是否退出截屏")
        line("# 动作可选值:")
        line("#   - \"none\"      : 无动作")
        line("#   - \"copy\"      : 复制图像到剪贴板")
        line("#   - \"pin\"       : 原地钉在屏幕上成为悬浮贴图")
        line("#   - \"quickSave\" : 免弹窗直接快捷保存")
        line("#   - \"saveAs\"    : 弹出另存为文件对话框")
        line("#   - \"ocr\"       : 执行 OCR 文字识别")
        line("snipDoubleClickAction: \(q(c.snipDoubleClickAction.rawValue))")
        line("snipDoubleClickExit: \(c.snipDoubleClickExit)")
        line("snipMiddleClickAction: \(q(c.snipMiddleClickAction.rawValue))")
        line("snipMiddleClickExit: \(c.snipMiddleClickExit)")
        line("snipEnterKeyAction: \(q(c.snipEnterKeyAction.rawValue))")
        line("snipEnterKeyExit: \(c.snipEnterKeyExit)")
        line("")

        // 4. 贴图设置
        line("# ==================== 4. 贴图设置 (Pin) ====================")
        line("")
        line("# 贴图悬浮窗阴影 / 默认不透明度百分比 (10 ~ 100) / 最大窗口像素边长 / 快速缩略图默认宽高")
        line("pinWindowShadow: \(c.pinWindowShadow)")
        line("pinDefaultOpacityPercent: \(c.pinDefaultOpacityPercent)")
        line("pinMaxWindowSize: \(c.pinMaxWindowSize)")
        line("pinThumbnailWidth: \(c.pinThumbnailWidth)")
        line("pinThumbnailHeight: \(c.pinThumbnailHeight)")
        line("")
        line("# 贴图交互行为开关")
        line("pinUseSnipPosition: \(c.pinUseSnipPosition)")
        line("pinZoomAtCursor: \(c.pinZoomAtCursor)")
        line("pinSmoothScaling: \(c.pinSmoothScaling)")
        line("pinToAllSpaces: \(c.pinToAllSpaces)")
        line("thumbnailAcceptsReset: \(c.thumbnailAcceptsReset)")
        line("translucentOnFlash: \(c.translucentOnFlash)")
        line("flashOnGroupSwitch: \(c.flashOnGroupSwitch)")
        line("hideAllIfPinPressedDuringFlash: \(c.hideAllIfPinPressedDuringFlash)")
        line("keepOriginalOnDragDrop: \(c.keepOriginalOnDragDrop)")
        line("confirmCloseMultiplePins: \(c.confirmCloseMultiplePins)")
        line("confirmDestroyMultiplePins: \(c.confirmDestroyMultiplePins)")
        line("flashOnNewPin: \(c.flashOnNewPin)")
        line("activateOnNewPin: \(c.activateOnNewPin)")
        line("")
        line("# 关闭后可在托盘菜单「恢复最近关闭的贴图」的最大缓存张数 (0 ~ 30)")
        line("recoverablePinCount: \(c.recoverablePinCount)")
        line("")
        line("# 剪贴板文字转贴图卡片配置 (按 F3 将复制的文本或颜色代码渲染为悬浮图片卡片)")
        line("enableTextToImagePin: \(c.enableTextToImagePin)")
        line("ignoreHTMLWhenConvertingText: \(c.ignoreHTMLWhenConvertingText)")
        line("doNotConvertFilePathsToPin: \(c.doNotConvertFilePathsToPin)")
        line("textPinPadding: \(c.textPinPadding)")
        line("textPinMaxWidth: \(c.textPinMaxWidth)")
        line("textPinFontName: \(q(c.textPinFontName))")
        line("textPinFontSize: \(f(c.textPinFontSize))")
        line("textPinBackgroundHex: \(q(c.textPinBackgroundHex))")
        line("textPinTextColorHex: \(q(c.textPinTextColorHex))")
        line("")

        // 5. 录屏与 GIF 设置
        line("# ==================== 5. 录屏与 GIF 设置 (Recording) ====================")
        line("")
        line("# 录屏默认采集帧率 (推荐可选值: 5, 15, 24, 30, 60)")
        line("recordingDefaultFPS: \(c.recordingDefaultFPS)")
        line("")
        line("# 录屏 H.264 视频编码画质档位")
        line("# 可选值:")
        line("#   - \"standard\" : 标准画质 (体积更小)")
        line("#   - \"high\"     : 高画质 (推荐)")
        line("#   - \"ultra\"    : 超清高码率")
        line("recordingVideoQuality: \(q(c.recordingVideoQuality.rawValue))")
        line("")
        line("# 点击开始录制前的倒计时秒数 (可选值: 0 表示无倒计时即点即录, 3 表示 3 秒倒计时)")
        line("recordingCountdownSeconds: \(c.recordingCountdownSeconds)")
        line("")
        line("# 录屏画面是否默认包含鼠标指针、鼠标点击波纹高亮、系统内部声音 (仅 MP4)、麦克风录音 (仅 MP4)")
        line("recordingShowCursor: \(c.recordingShowCursor)")
        line("recordingShowClickHighlight: \(c.recordingShowClickHighlight)")
        line("recordingCaptureSystemAudio: \(c.recordingCaptureSystemAudio)")
        line("recordingCaptureMicrophone: \(c.recordingCaptureMicrophone)")
        line("")
        line("# 录屏完成回放预览窗的默认导出格式")
        line("# 可选值:")
        line("#   - \"mp4\" : MP4 视频 (硬件 H.264 编码，保留音轨)")
        line("#   - \"gif\" : GIF 动图 (支持帧率抽帧、缩放与底部播放进度条)")
        line("recordingDefaultExportFormat: \(q(c.recordingDefaultExportFormat.rawValue))")
        line("")
        line("# GIF 导出默认帧率 (推荐可选值: 10, 15, 24)、默认缩放百分比 (100, 75, 50) 及是否叠加底部播放进度条")
        line("recordingGIFDefaultFPS: \(c.recordingGIFDefaultFPS)")
        line("recordingGIFScalePercent: \(c.recordingGIFScalePercent)")
        line("recordingGIFShowProgressBar: \(c.recordingGIFShowProgressBar)")
        line("")

        // 6. 输出与文件命名
        line("# ==================== 6. 输出与文件命名 (Output) ====================")
        line("")
        line("# 图像保存质量 (-1 表示 PNG 无损默认；0 ~ 100 表示 JPEG 有损压缩质量)")
        line("outputImageQuality: \(c.outputImageQuality)")
        line("")
        line("# 文件命名模板支持在 $...$ 中嵌入时间占位符，例如: Gecko_$yyyy-MM-dd_HH-mm-ss$.png")
        line("manualSavePattern: \(q(c.manualSavePattern))")
        line("rememberLastImageExtension: \(c.rememberLastImageExtension)")
        line("lastUsedImageExtension: \(q(c.lastUsedImageExtension))")
        line("")
        line("# 快捷保存 (⇧⌘S) 是否发送系统横幅通知及目标路径模板 (支持 ~ 家目录缩写)")
        line("quickSaveShowNotification: \(c.quickSaveShowNotification)")
        line("quickSavePathPattern: \(q(PathFormatter.abbreviateWithTilde(c.quickSavePathPattern)))")
        line("")
        line("# 自动保存：每次完成截屏后是否静默保存副本及目标路径模板")
        line("autoSaveEnabled: \(c.autoSaveEnabled)")
        line("autoSavePathPattern: \(q(PathFormatter.abbreviateWithTilde(c.autoSavePathPattern)))")
        line("")

        // 7. 快捷键与鼠标绑定
        line("# ==================== 7. 快捷键与鼠标控制 (Hotkeys & Mouse) ====================")
        line("# 快捷键格式说明: 使用 '+' 连接修饰键与主键，修饰键支持 Ctrl / Opt / Shift / Cmd (或 ⌃ / ⌥ / ⇧ / ⌘)，留空 \"\" 表示禁用")
        line("# 示例: \"F1\", \"Cmd+F1\", \"Shift+F1\", \"Ctrl+Cmd+A\", \"F3\", \"Shift+F3\", \"Cmd+P\", \"\"")
        line("")
        line("# 全局快捷键：截屏 / 截屏并自动复制 / 自定义截屏(上次区域) / 贴图 / 隐藏或显示所有贴图 / 切换贴图组 / 开关鼠标穿透")
        line("snipHotkey: \(q(c.snipHotkey.yamlString))")
        line("snipAndCopyHotkey: \(q(c.snipAndCopyHotkey.yamlString))")
        line("customSnipHotkey: \(q(c.customSnipHotkey.yamlString))")
        line("pinHotkey: \(q(c.pinHotkey.yamlString))")
        line("togglePinsHotkey: \(q(c.togglePinsHotkey.yamlString))")
        line("switchPinGroupHotkey: \(q(c.switchPinGroupHotkey.yamlString))")
        line("toggleClickThroughHotkey: \(q(c.toggleClickThroughHotkey.yamlString))")
        line("")
        line("# 应用内快捷键：打印当前截屏或贴图，以及切换到各标注工具（默认留空 \"\" 对齐原版 Snipaste，可按需绑定单键或组合键）")
        line("inAppPrintHotkey: \(q(c.inAppPrintHotkey.yamlString))")
        line("toolRectangleHotkey: \(q(c.toolRectangleHotkey.yamlString))")
        line("toolEllipseHotkey: \(q(c.toolEllipseHotkey.yamlString))")
        line("toolLineHotkey: \(q(c.toolLineHotkey.yamlString))")
        line("toolArrowHotkey: \(q(c.toolArrowHotkey.yamlString))")
        line("toolPencilHotkey: \(q(c.toolPencilHotkey.yamlString))")
        line("toolMarkerHotkey: \(q(c.toolMarkerHotkey.yamlString))")
        line("toolMosaicHotkey: \(q(c.toolMosaicHotkey.yamlString))")
        line("toolTextHotkey: \(q(c.toolTextHotkey.yamlString))")
        line("toolCounterHotkey: \(q(c.toolCounterHotkey.yamlString))")
        line("toolEraserHotkey: \(q(c.toolEraserHotkey.yamlString))")
        line("")
        line("# 贴图鼠标滚轮与点击绑定枚举可选值说明:")
        line("#   mod / mod1 / mod2 (修饰键): \"none\" (无), \"cmd\" (⌘), \"shift\" (⇧), \"opt\" (⌥), \"ctrl\" (⌃)")
        line("#   wheel (滚轮触发)          : \"wheel\" (鼠标滚轮), \"none\" (无)")
        line("#   keyStep (键盘步进)        : \"plusMinus\" (+/- 键), \"none\" (无)")
        line("#   trigger (鼠标点击动作)    : \"leftDoubleClick\" (左键双击), \"middleClick\" (中键单击), \"rightClick\" (右键单击), \"rightDrag\" (右键拖拽)")
        wheelBlock("mouseZoomPin", comment: "贴图无级缩放绑定", b: c.mouseZoomPin)
        wheelBlock("mouseOpacityPin", comment: "贴图调整不透明度绑定", b: c.mouseOpacityPin)
        clickBlock("mouseClosePin", comment: "关闭贴图鼠标绑定", b: c.mouseClosePin)
        clickBlock("mouseResetPin", comment: "重置贴图(100%还原)鼠标绑定", b: c.mouseResetPin)
        clickBlock("mouseQuickThumbnailPin", comment: "切换快速缩略图鼠标绑定", b: c.mouseQuickThumbnailPin)
        clickBlock("mouseRegionThumbnailPin", comment: "局部选区缩略图鼠标绑定", b: c.mouseRegionThumbnailPin)
        clickBlock("mouseCopyTextPin", comment: "复制贴图源文本/OCR文字鼠标绑定", b: c.mouseCopyTextPin)
        line("")

        // 8. OCR 文字识别
        line("# ==================== 8. OCR 文字识别 (Vision & OpenAI LLM) ====================")
        line("")
        line("# 默认 OCR 识别引擎")
        line("# 可选值:")
        line("#   - \"vision\" : macOS 原生系统 Vision 引擎 (内置 Swift 预编译脚本，离线极速)")
        line("#   - \"llm\"    : OpenAI 兼容多模态大模型接口 (/v1/chat/completions)")
        line("ocrPrimaryEngine: \(q(c.ocrPrimaryEngine.rawValue))")
        line("")
        line("# 识别完成后是否自动将文本复制到剪贴板 (true / false)")
        line("ocrAutoCopyResult: \(c.ocrAutoCopyResult)")
        line("")
        line("# 系统 Vision 引擎识别语种列表 (逗号分隔) 与可选外部自定义 .swift 脚本路径 (留空使用内置引擎)")
        line("ocrVisionLanguages: \(q(c.ocrVisionLanguages))")
        line("ocrCustomVisionScriptPath: \(q(PathFormatter.abbreviateWithTilde(c.ocrCustomVisionScriptPath)))")
        line("")
        line("# OpenAI 兼容多模态大模型接口配置 (当 ocrPrimaryEngine 为 \"llm\" 时使用)")
        line("ocrLLMBaseURL: \(q(c.ocrLLMBaseURL))")
        line("ocrLLMAPIKey: \(q(c.ocrLLMAPIKey))")
        line("ocrLLMModel: \(q(c.ocrLLMModel))")
        line("ocrLLMPrompt: \(q(c.ocrLLMPrompt))")
        line("")

        // 9. 翻译设置 (Swift TranslationSession + LLM)
        line("# ==================== 9. 文本翻译 (TranslationSession & OpenAI LLM) ====================")
        line("")
        line("# OCR 结果窗默认翻译引擎")
        line("# 可选值:")
        line("#   - \"apple\" : macOS 15+ 原生 Swift Translation 框架 (TranslationSession 本地离线神经网络翻译，优先推荐)")
        line("#   - \"llm\"   : OpenAI 兼容大模型接口翻译 (/v1/chat/completions)")
        line("translationPrimaryEngine: \(q(c.translationPrimaryEngine.rawValue))")
        line("")
        line("# 默认翻译语言方向")
        line("# 可选值:")
        line("#   - \"auto\"  : 自动检测原文语种，默认翻译为当前应用的显示语言 (如原文已是当前显示语言则自动中英互译)")
        line("#   - \"zh-en\" : 强制 中文 → 英文")
        line("#   - \"en-zh\" : 强制 英文 → 中文")
        line("translationDefaultDirection: \(q(c.translationDefaultDirection.rawValue))")
        line("")
        line("# 使用 LLM 翻译时，是否直接复用上方 OCR 的 OpenAI 接口配置 (Base URL / API Key / Model) (true / false)")
        line("translationReuseOCRLLM: \(c.translationReuseOCRLLM)")
        line("")
        line("# 独立翻译 LLM 接口配置 (仅当 translationReuseOCRLLM 为 false 时生效) 及翻译系统提示词 ({target_language} 为目标语言占位符)")
        line("translationLLMBaseURL: \(q(c.translationLLMBaseURL))")
        line("translationLLMAPIKey: \(q(c.translationLLMAPIKey))")
        line("translationLLMModel: \(q(c.translationLLMModel))")
        line("translationLLMPrompt: \(q(c.translationLLMPrompt))")
        line("")

        return out.joined(separator: "\n")
    }

    /// Parses a YAML configuration string (ignoring `#` comments outside quotes) into `GeckoConfigPayload`.
    /// Also transparently accepts legacy JSON strings for seamless migration.
    public static func decode(_ text: String) -> GeckoConfigPayload? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Transparently support legacy JSON payload if encountered
        if trimmed.first == "{",
           let data = trimmed.data(using: .utf8),
           let jsonDecoded = try? JSONDecoder().decode(GeckoConfigPayload.self, from: data) {
            return jsonDecoded
        }

        var topScalars: [String: String] = [:]
        var nestedMaps: [String: [String: String]] = [:]
        var currentSectionKey: String?
        var parsedAnyEntry = false

        let rawLines = text.components(separatedBy: .newlines)
        for rawLine in rawLines {
            let cleanLine = stripYAMLComment(from: rawLine)
            let rightTrimmed = cleanLine.trimmingCharacters(in: .whitespaces)
            if rightTrimmed.isEmpty || rightTrimmed == "---" || rightTrimmed == "..." {
                continue
            }

            let leadingSpaces = cleanLine.prefix(while: { $0 == " " || $0 == "\t" }).count
            if leadingSpaces > 0, let parent = currentSectionKey {
                if let (subKey, subVal) = splitKeyValue(rightTrimmed) {
                    nestedMaps[parent, default: [:]][subKey] = unquoteYAMLScalar(subVal)
                    parsedAnyEntry = true
                }
                continue
            }

            guard let (key, rawVal) = splitKeyValue(rightTrimmed) else {
                continue
            }

            let valTrimmed = rawVal.trimmingCharacters(in: .whitespaces)
            if valTrimmed.isEmpty {
                currentSectionKey = key
                nestedMaps[key] = nestedMaps[key] ?? [:]
                parsedAnyEntry = true
            } else if valTrimmed.hasPrefix("{") && valTrimmed.hasSuffix("}") {
                currentSectionKey = nil
                let inner = String(valTrimmed.dropFirst().dropLast())
                var map: [String: String] = [:]
                for pair in splitInlineFlowPairs(inner) {
                    if let (k, v) = splitKeyValue(pair) {
                        map[k] = unquoteYAMLScalar(v)
                    }
                }
                nestedMaps[key] = map
                parsedAnyEntry = true
            } else {
                currentSectionKey = nil
                topScalars[key] = unquoteYAMLScalar(valTrimmed)
                parsedAnyEntry = true
            }
        }

        guard parsedAnyEntry else { return nil }

        var c = GeckoConfigPayload()

        func bool(_ key: String, into target: inout Bool) {
            guard let v = topScalars[key]?.lowercased() else { return }
            switch v {
            case "true", "yes", "on", "1": target = true
            case "false", "no", "off", "0": target = false
            default: break
            }
        }
        func int(_ key: String, into target: inout Int) {
            if let s = topScalars[key], let v = Int(s) { target = v }
        }
        func double(_ key: String, into target: inout Double) {
            if let s = topScalars[key], let v = Double(s) { target = v }
        }
        func str(_ key: String, into target: inout String) {
            if let s = topScalars[key] { target = s }
        }
        func rawEnum<E: RawRepresentable>(_ key: String, into target: inout E) where E.RawValue == String {
            guard let s = topScalars[key] else { return }
            if let exact = E(rawValue: s) {
                target = exact
            }
        }
        func hotkey(_ key: String, into target: inout HotkeyBinding) {
            if let s = topScalars[key], let parsed = HotkeyBinding.fromYAMLString(s) {
                target = parsed
            } else if let map = nestedMaps[key] {
                let enabled = (map["isEnabled"]?.lowercased() != "false")
                let code = map["keyCode"].flatMap { UInt32($0) } ?? target.keyCode
                let mods = map["carbonModifiers"].flatMap { UInt32($0) } ?? target.carbonModifiers
                target = HotkeyBinding(keyCode: code, carbonModifiers: mods, isEnabled: enabled)
            }
        }
        func wheel(_ key: String, into target: inout PinWheelBinding) {
            guard let map = nestedMaps[key] else { return }
            if let s = map["mod1"], let v = PinModifierOption(rawValue: s) { target.mod1 = v }
            if let s = map["mod2"], let v = PinModifierOption(rawValue: s) { target.mod2 = v }
            if let s = map["wheel"], let v = PinScrollTrigger(rawValue: s) { target.wheel = v }
            if let s = map["keyStep"], let v = PinKeyStepTrigger(rawValue: s) { target.keyStep = v }
        }
        func click(_ key: String, into target: inout PinClickBinding) {
            guard let map = nestedMaps[key] else { return }
            if let s = map["mod"], let v = PinModifierOption(rawValue: s) { target.mod = v }
            if let s = map["trigger"], let v = PinMouseTrigger(rawValue: s) { target.trigger = v }
        }

        // 1. 常规
        rawEnum("displayLanguage", into: &c.displayLanguage)
        bool("launchAtLogin", into: &c.launchAtLogin)
        bool("autoBackup", into: &c.autoBackup)
        bool("enhancedTrayMenu", into: &c.enhancedTrayMenu)
        bool("enableLongScreenshot", into: &c.enableLongScreenshot)
        bool("enableVideoRecording", into: &c.enableVideoRecording)
        bool("enableOCR", into: &c.enableOCR)
        rawEnum("logLevel", into: &c.logLevel)

        // 2. 界面与放大镜
        str("uiFontName", into: &c.uiFontName)
        double("uiFontSize", into: &c.uiFontSize)
        str("themeColorHex", into: &c.themeColorHex)
        rawEnum("colorFormat", into: &c.colorFormat)
        bool("hideHexHash", into: &c.hideHexHash)
        bool("hexUppercase", into: &c.hexUppercase)
        rawEnum("magnifierColorSpace", into: &c.magnifierColorSpace)
        bool("magnifierShowTips", into: &c.magnifierShowTips)

        // 3. 截屏
        int("borderWidth", into: &c.borderWidth)
        str("maskColorHex", into: &c.maskColorHex)
        double("maskOpacity", into: &c.maskOpacity)
        bool("showAnchors", into: &c.showAnchors)
        str("anchorBorderColorHex", into: &c.anchorBorderColorHex)
        bool("magnifierShowMask", into: &c.magnifierShowMask)
        bool("magnifierShowBorder", into: &c.magnifierShowBorder)
        bool("magnifierShowAnchors", into: &c.magnifierShowAnchors)
        bool("showFullScreenCrosshair", into: &c.showFullScreenCrosshair)
        bool("disableAuxiliaryLines", into: &c.disableAuxiliaryLines)
        bool("showShortcutHints", into: &c.showShortcutHints)

        bool("autoDetectWindows", into: &c.autoDetectWindows)
        bool("hide1x1Hint", into: &c.hide1x1Hint)
        bool("autoDetectUIElements", into: &c.autoDetectUIElements)
        bool("captureCursor", into: &c.captureCursor)
        bool("completelyDisableCursor", into: &c.completelyDisableCursor)
        bool("hidePinsDuringSnip", into: &c.hidePinsDuringSnip)
        int("maxHistoryRegions", into: &c.maxHistoryRegions)
        bool("loopHistoryRegions", into: &c.loopHistoryRegions)
        int("maxHistoryRecords", into: &c.maxHistoryRecords)
        str("soundFilePath", into: &c.soundFilePath)
        bool("playSoundOnCopy", into: &c.playSoundOnCopy)
        bool("playSoundOnQuickSave", into: &c.playSoundOnQuickSave)

        bool("disableSnipScrollWheel", into: &c.disableSnipScrollWheel)
        bool("confirmOnEscSnip", into: &c.confirmOnEscSnip)
        bool("ignoreSimulatedCopy", into: &c.ignoreSimulatedCopy)
        rawEnum("snipDoubleClickAction", into: &c.snipDoubleClickAction)
        bool("snipDoubleClickExit", into: &c.snipDoubleClickExit)
        rawEnum("snipMiddleClickAction", into: &c.snipMiddleClickAction)
        bool("snipMiddleClickExit", into: &c.snipMiddleClickExit)
        rawEnum("snipEnterKeyAction", into: &c.snipEnterKeyAction)
        bool("snipEnterKeyExit", into: &c.snipEnterKeyExit)

        // 4. 贴图
        bool("pinWindowShadow", into: &c.pinWindowShadow)
        int("pinDefaultOpacityPercent", into: &c.pinDefaultOpacityPercent)
        int("pinMaxWindowSize", into: &c.pinMaxWindowSize)
        int("pinThumbnailWidth", into: &c.pinThumbnailWidth)
        int("pinThumbnailHeight", into: &c.pinThumbnailHeight)

        bool("pinUseSnipPosition", into: &c.pinUseSnipPosition)
        bool("pinZoomAtCursor", into: &c.pinZoomAtCursor)
        bool("pinSmoothScaling", into: &c.pinSmoothScaling)
        bool("pinToAllSpaces", into: &c.pinToAllSpaces)
        bool("thumbnailAcceptsReset", into: &c.thumbnailAcceptsReset)
        bool("translucentOnFlash", into: &c.translucentOnFlash)
        bool("flashOnGroupSwitch", into: &c.flashOnGroupSwitch)
        bool("hideAllIfPinPressedDuringFlash", into: &c.hideAllIfPinPressedDuringFlash)
        bool("keepOriginalOnDragDrop", into: &c.keepOriginalOnDragDrop)
        bool("confirmCloseMultiplePins", into: &c.confirmCloseMultiplePins)
        bool("confirmDestroyMultiplePins", into: &c.confirmDestroyMultiplePins)
        bool("flashOnNewPin", into: &c.flashOnNewPin)
        bool("activateOnNewPin", into: &c.activateOnNewPin)
        int("recoverablePinCount", into: &c.recoverablePinCount)

        bool("enableTextToImagePin", into: &c.enableTextToImagePin)
        bool("ignoreHTMLWhenConvertingText", into: &c.ignoreHTMLWhenConvertingText)
        bool("doNotConvertFilePathsToPin", into: &c.doNotConvertFilePathsToPin)
        int("textPinPadding", into: &c.textPinPadding)
        int("textPinMaxWidth", into: &c.textPinMaxWidth)
        str("textPinFontName", into: &c.textPinFontName)
        double("textPinFontSize", into: &c.textPinFontSize)
        str("textPinBackgroundHex", into: &c.textPinBackgroundHex)
        str("textPinTextColorHex", into: &c.textPinTextColorHex)

        // 5. 录屏与 GIF
        int("recordingDefaultFPS", into: &c.recordingDefaultFPS)
        rawEnum("recordingVideoQuality", into: &c.recordingVideoQuality)
        int("recordingCountdownSeconds", into: &c.recordingCountdownSeconds)
        bool("recordingShowCursor", into: &c.recordingShowCursor)
        bool("recordingShowClickHighlight", into: &c.recordingShowClickHighlight)
        bool("recordingCaptureSystemAudio", into: &c.recordingCaptureSystemAudio)
        bool("recordingCaptureMicrophone", into: &c.recordingCaptureMicrophone)
        rawEnum("recordingDefaultExportFormat", into: &c.recordingDefaultExportFormat)
        int("recordingGIFDefaultFPS", into: &c.recordingGIFDefaultFPS)
        int("recordingGIFScalePercent", into: &c.recordingGIFScalePercent)
        bool("recordingGIFShowProgressBar", into: &c.recordingGIFShowProgressBar)

        // 6. 输出
        int("outputImageQuality", into: &c.outputImageQuality)
        str("manualSavePattern", into: &c.manualSavePattern)
        bool("rememberLastImageExtension", into: &c.rememberLastImageExtension)
        str("lastUsedImageExtension", into: &c.lastUsedImageExtension)
        bool("quickSaveShowNotification", into: &c.quickSaveShowNotification)
        str("quickSavePathPattern", into: &c.quickSavePathPattern)
        bool("autoSaveEnabled", into: &c.autoSaveEnabled)
        str("autoSavePathPattern", into: &c.autoSavePathPattern)

        // 7. 快捷键与鼠标
        hotkey("snipHotkey", into: &c.snipHotkey)
        hotkey("snipAndCopyHotkey", into: &c.snipAndCopyHotkey)
        hotkey("customSnipHotkey", into: &c.customSnipHotkey)
        hotkey("pinHotkey", into: &c.pinHotkey)
        hotkey("togglePinsHotkey", into: &c.togglePinsHotkey)
        hotkey("switchPinGroupHotkey", into: &c.switchPinGroupHotkey)
        hotkey("toggleClickThroughHotkey", into: &c.toggleClickThroughHotkey)
        hotkey("inAppPrintHotkey", into: &c.inAppPrintHotkey)
        hotkey("toolRectangleHotkey", into: &c.toolRectangleHotkey)
        hotkey("toolEllipseHotkey", into: &c.toolEllipseHotkey)
        hotkey("toolLineHotkey", into: &c.toolLineHotkey)
        hotkey("toolArrowHotkey", into: &c.toolArrowHotkey)
        hotkey("toolPencilHotkey", into: &c.toolPencilHotkey)
        hotkey("toolMarkerHotkey", into: &c.toolMarkerHotkey)
        hotkey("toolMosaicHotkey", into: &c.toolMosaicHotkey)
        hotkey("toolTextHotkey", into: &c.toolTextHotkey)
        hotkey("toolCounterHotkey", into: &c.toolCounterHotkey)
        hotkey("toolEraserHotkey", into: &c.toolEraserHotkey)

        wheel("mouseZoomPin", into: &c.mouseZoomPin)
        wheel("mouseOpacityPin", into: &c.mouseOpacityPin)
        click("mouseClosePin", into: &c.mouseClosePin)
        click("mouseResetPin", into: &c.mouseResetPin)
        click("mouseQuickThumbnailPin", into: &c.mouseQuickThumbnailPin)
        click("mouseRegionThumbnailPin", into: &c.mouseRegionThumbnailPin)
        click("mouseCopyTextPin", into: &c.mouseCopyTextPin)

        // 8. OCR
        rawEnum("ocrPrimaryEngine", into: &c.ocrPrimaryEngine)
        bool("ocrAutoCopyResult", into: &c.ocrAutoCopyResult)
        str("ocrVisionLanguages", into: &c.ocrVisionLanguages)
        str("ocrCustomVisionScriptPath", into: &c.ocrCustomVisionScriptPath)
        str("ocrLLMBaseURL", into: &c.ocrLLMBaseURL)
        str("ocrLLMAPIKey", into: &c.ocrLLMAPIKey)
        str("ocrLLMModel", into: &c.ocrLLMModel)
        str("ocrLLMPrompt", into: &c.ocrLLMPrompt)

        // 9. Translation
        rawEnum("translationPrimaryEngine", into: &c.translationPrimaryEngine)
        rawEnum("translationDefaultDirection", into: &c.translationDefaultDirection)
        bool("translationReuseOCRLLM", into: &c.translationReuseOCRLLM)
        str("translationLLMBaseURL", into: &c.translationLLMBaseURL)
        str("translationLLMAPIKey", into: &c.translationLLMAPIKey)
        str("translationLLMModel", into: &c.translationLLMModel)
        str("translationLLMPrompt", into: &c.translationLLMPrompt)

        return c
    }

    // MARK: - Lexical Helpers (Quote-Aware Comment & String Escaping)

    private static func escapeYAMLString(_ s: String) -> String {
        var escaped = "\""
        for ch in s {
            switch ch {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            default:   escaped.append(ch)
            }
        }
        escaped += "\""
        return escaped
    }

    /// Strips `# ...` comments outside single/double quotes (preserving `"#18A0FB"` hex strings intact!).
    private static func stripYAMLComment(from line: String) -> String {
        var result = ""
        var inSingle = false
        var inDouble = false
        var escaped = false
        var prevChar: Character?

        for ch in line {
            if escaped {
                result.append(ch)
                escaped = false
                prevChar = ch
                continue
            }
            if ch == "\\" && inDouble {
                result.append(ch)
                escaped = true
                prevChar = ch
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                result.append(ch)
                prevChar = ch
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                result.append(ch)
                prevChar = ch
                continue
            }
            if ch == "#" && !inSingle && !inDouble {
                // In YAML, `#` starts a comment when at start of line or preceded by whitespace
                if prevChar == nil || prevChar == " " || prevChar == "\t" {
                    break
                }
            }
            result.append(ch)
            prevChar = ch
        }
        return result
    }

    private static func splitKeyValue(_ line: String) -> (String, String)? {
        var inSingle = false
        var inDouble = false
        var escaped = false

        for idx in line.indices {
            let ch = line[idx]
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" && inDouble {
                escaped = true
                continue
            }
            if ch == "'" && !inDouble { inSingle.toggle(); continue }
            if ch == "\"" && !inSingle { inDouble.toggle(); continue }
            if ch == ":" && !inSingle && !inDouble {
                let nextIdx = line.index(after: idx)
                // In YAML, `key:` is either at end of line or followed by whitespace
                if nextIdx == line.endIndex || line[nextIdx] == " " || line[nextIdx] == "\t" {
                    let key = line[..<idx].trimmingCharacters(in: .whitespaces)
                    let val = nextIdx < line.endIndex ? String(line[nextIdx...]).trimmingCharacters(in: .whitespaces) : ""
                    guard !key.isEmpty else { return nil }
                    return (key, val)
                }
            }
        }
        return nil
    }

    private static func splitInlineFlowPairs(_ inner: String) -> [String] {
        var pairs: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaped = false

        for ch in inner {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && inDouble {
                current.append(ch)
                escaped = true
                continue
            }
            if ch == "'" && !inDouble { inSingle.toggle(); current.append(ch); continue }
            if ch == "\"" && !inSingle { inDouble.toggle(); current.append(ch); continue }
            if ch == "," && !inSingle && !inDouble {
                pairs.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                continue
            }
            current.append(ch)
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { pairs.append(tail) }
        return pairs
    }

    private static func unquoteYAMLScalar(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count >= 2 else { return s }
        if s.first == "\"" && s.last == "\"" {
            let inner = s.dropFirst().dropLast()
            var out = ""
            var escaped = false
            for ch in inner {
                if escaped {
                    switch ch {
                    case "n":  out.append("\n")
                    case "r":  out.append("\r")
                    case "t":  out.append("\t")
                    case "\"": out.append("\"")
                    case "\\": out.append("\\")
                    default:   out.append(ch)
                    }
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else {
                    out.append(ch)
                }
            }
            return out
        }
        if s.first == "'" && s.last == "'" {
            return String(s.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        }
        return s
    }
}
