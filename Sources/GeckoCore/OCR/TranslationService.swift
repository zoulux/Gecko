import AppKit
import Foundation
import NaturalLanguage
import SwiftUI
import Translation

// MARK: - Translation Enums & Models

public enum TranslationEngineType: String, CaseIterable, Codable, Sendable {
    case appleTranslation = "apple"
    case openAICompatibleLLM = "llm"

    public var displayName: String {
        switch self {
        case .appleTranslation:
            return tr("系统 Translation 框架 (TranslationSession，离线优先)", "Apple Translation (TranslationSession, On-Device)")
        case .openAICompatibleLLM:
            return tr("OpenAI 兼容大模型翻译 (LLM)", "OpenAI-Compatible LLM Translation")
        }
    }

    public var shortBadgeName: String {
        switch self {
        case .appleTranslation: return tr("系统离线翻译", "Apple Translation")
        case .openAICompatibleLLM: return "LLM"
        }
    }
}

public enum TranslationDirectionOption: String, CaseIterable, Codable, Sendable {
    case auto = "auto"
    case zhToEn = "zh-en"
    case enToZh = "en-zh"

    public var displayName: String {
        switch self {
        case .auto:   return tr("自动检测", "Auto Detect")
        case .zhToEn: return tr("中文 → 英文", "Chinese → English")
        case .enToZh: return tr("英文 → 中文", "English → Chinese")
        }
    }

    public var compactLabel: String {
        switch self {
        case .auto:   return tr("自动检测", "Auto Detect")
        case .zhToEn: return tr("中 → 英", "ZH → EN")
        case .enToZh: return tr("英 → 中", "EN → ZH")
        }
    }
}

public enum AppleLanguagePackState: Equatable, Sendable {
    case installed
    case needsDownload
    case unsupported
}

public struct ResolvedTranslationPair: Equatable, Sendable {
    public let sourceIdentifier: String
    public let targetIdentifier: String

    public init(sourceIdentifier: String, targetIdentifier: String) {
        self.sourceIdentifier = sourceIdentifier
        self.targetIdentifier = targetIdentifier
    }

    public var sourceLanguage: Locale.Language {
        Locale.Language(identifier: sourceIdentifier)
    }

    public var targetLanguage: Locale.Language {
        Locale.Language(identifier: targetIdentifier)
    }

    public var targetPromptLanguageName: String {
        if targetIdentifier.lowercased().hasPrefix("zh") {
            return "简体中文 (Simplified Chinese)"
        }
        if targetIdentifier.lowercased().hasPrefix("en") {
            return "English"
        }
        return targetIdentifier
    }

    public var pairBadgeText: String {
        func friendly(_ id: String) -> String {
            let low = id.lowercased()
            if low.hasPrefix("zh-hant") { return tr("繁中", "ZH-Hant") }
            if low.hasPrefix("zh") { return tr("中文", "ZH") }
            if low.hasPrefix("en") { return tr("英文", "EN") }
            if low.hasPrefix("ja") { return tr("日文", "JA") }
            if low.hasPrefix("ko") { return tr("韩文", "KO") }
            if low.hasPrefix("fr") { return tr("法文", "FR") }
            if low.hasPrefix("de") { return tr("德文", "DE") }
            if low.hasPrefix("es") { return tr("西文", "ES") }
            return id.uppercased()
        }
        return "\(friendly(sourceIdentifier)) → \(friendly(targetIdentifier))"
    }
}

public struct OpenAICompatibleTranslationConfig: Sendable, Equatable {
    public var baseURL: String
    public var apiKey: String
    public var model: String
    public var promptTemplate: String

    public init(
        baseURL: String,
        apiKey: String,
        model: String,
        promptTemplate: String
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.promptTemplate = promptTemplate
    }

    public var isConfigured: Bool {
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let mdl = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty && !mdl.isEmpty else { return false }
        return !key.isEmpty || AppPreferences.isLocalOrLANEndpoint(base)
    }
}

public struct TranslationOutput: Sendable, Equatable {
    public let translatedText: String
    public let engineUsed: TranslationEngineType
    public let pair: ResolvedTranslationPair
    public let elapsedMs: Int
}

public enum TranslationServiceError: LocalizedError {
    case emptyInput
    case applePackNotInstalled(ResolvedTranslationPair)
    case applePairUnsupported(ResolvedTranslationPair)
    case llmNotConfigured
    case invalidLLMURL(String)
    case llmHTTPError(Int, String)
    case llmEmptyResponse
    case downloadCancelledOrFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyInput:
            return tr("待翻译文本为空", "Input text is empty")
        case .applePackNotInstalled(let pair):
            return tr("本地尚未安装「\(pair.pairBadgeText)」离线翻译语言包", "Local offline translation pack (\(pair.pairBadgeText)) is not installed yet")
        case .applePairUnsupported(let pair):
            return tr("系统暂不支持「\(pair.pairBadgeText)」离线语言对，请切换为 LLM 翻译", "Apple Translation does not support \(pair.pairBadgeText); switch to LLM")
        case .llmNotConfigured:
            return tr("尚未配置 OpenAI 兼容大模型 API Key（可在首选项 → 高级 → 文本翻译中配置）", "OpenAI-compatible LLM API Key is not configured (Preferences → Advanced → Translation)")
        case .invalidLLMURL(let url):
            return tr("无效的 LLM Base URL: \(url)", "Invalid LLM Base URL: \(url)")
        case .llmHTTPError(let code, let msg):
            return "LLM HTTP \(code): \(msg)"
        case .llmEmptyResponse:
            return tr("大模型返回译文为空", "LLM returned an empty translation")
        case .downloadCancelledOrFailed(let msg):
            return msg
        }
    }
}

// MARK: - Automatic Language Direction Detector (NaturalLanguage + CJK Heuristic)

public enum TranslationLanguageDetector {
    /// Automatically detects the source text's language and translates it into the app's current display language
    /// (`zh-Hans` when app UI is Simplified Chinese, `en` when app UI is English).
    /// If the source text is already in the app's current display language, falls back to the complementary language (`zh-Hans ⇄ en`).
    public static func resolvePair(
        for text: String,
        direction: TranslationDirectionOption,
        appLanguage: AppDisplayLanguage = L10n.currentLanguage
    ) -> ResolvedTranslationPair {
        switch direction {
        case .zhToEn:
            return ResolvedTranslationPair(sourceIdentifier: "zh-Hans", targetIdentifier: "en")
        case .enToZh:
            return ResolvedTranslationPair(sourceIdentifier: "en", targetIdentifier: "zh-Hans")
        case .auto:
            break
        }

        let appTargetID = (appLanguage == .en) ? "en" : "zh-Hans"
        let detectedSourceID = detectSourceLanguageIdentifier(for: text, defaultFallback: (appLanguage == .en) ? "zh-Hans" : "en")

        // If source text is already in the app's display language, translate to the complementary language so TranslationSession never errors on same-language
        let sourceIsChinese = detectedSourceID.lowercased().hasPrefix("zh")
        let targetIsChinese = appTargetID.lowercased().hasPrefix("zh")
        if sourceIsChinese && targetIsChinese {
            return ResolvedTranslationPair(sourceIdentifier: detectedSourceID, targetIdentifier: "en")
        }
        if detectedSourceID.lowercased().hasPrefix("en") && appTargetID == "en" {
            return ResolvedTranslationPair(sourceIdentifier: "en", targetIdentifier: "zh-Hans")
        }

        return ResolvedTranslationPair(sourceIdentifier: detectedSourceID, targetIdentifier: appTargetID)
    }

    public static func detectSourceLanguageIdentifier(for text: String, defaultFallback: String = "en") -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return defaultFallback
        }

        var hanCount = 0
        var kanaCount = 0
        var hangulCount = 0
        var latinCount = 0
        for scalar in trimmed.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || (0xF900...0xFAFF).contains(v) {
                hanCount += 1
            } else if (0x3040...0x30FF).contains(v) {
                kanaCount += 1
            } else if (0xAC00...0xD7AF).contains(v) {
                hangulCount += 1
            } else if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v) {
                latinCount += 1
            }
        }

        if hangulCount >= 2 && hangulCount >= kanaCount {
            return "ko"
        }
        if kanaCount >= 2 {
            return "ja"
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(trimmed)
        let dominant = recognizer.dominantLanguage

        if dominant == .traditionalChinese { return "zh-Hant" }
        if dominant == .simplifiedChinese  { return "zh-Hans" }

        // Mixed Chinese + English code/tech text: each Chinese character carries ~4-5 Latin letters of semantic weight
        if hanCount >= 2 && (hanCount * 5 >= latinCount) {
            return "zh-Hans"
        }

        if let dom = dominant {
            switch dom {
            case .english:    return "en"
            case .japanese:   return "ja"
            case .korean:     return "ko"
            case .french:     return "fr"
            case .german:     return "de"
            case .spanish:    return "es"
            case .italian:    return "it"
            case .portuguese: return "pt"
            case .russian:    return "ru"
            case .arabic:     return "ar"
            case .vietnamese: return "vi"
            case .thai:       return "th"
            case .dutch:      return "nl"
            case .polish:     return "pl"
            case .turkish:    return "tr"
            case .ukrainian:  return "uk"
            case .indonesian: return "id"
            default: break
            }
        }

        if hanCount >= 1 && latinCount == 0 {
            return "zh-Hans"
        }
        return "en"
    }
}

// MARK: - Foreground SwiftUI `.translationTask` Host Window for System Language Pack Download & Execution

private struct SystemTranslationHostView: View {
    let pair: ResolvedTranslationPair
    let linesToTranslate: [String]
    let onCompleted: (Result<[String], Error>) -> Void
    let onCancelClicked: () -> Void

    @State private var configuration: TranslationSession.Configuration?

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.regular)
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr("正在准备系统离线翻译语言包 (\(pair.pairBadgeText))", "Preparing Apple Translation Pack (\(pair.pairBadgeText))"))
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(
                        tr(
                            "若弹出 macOS 系统下载提示，请点击「下载」并稍候；安装完成后将自动执行翻译。",
                            "If macOS prompts to download the language model, click Download and wait—translation will finish automatically."
                        )
                    )
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }

            HStack {
                Button(tr("打开系统翻译设置...", "System Translation Settings...")) {
                    TranslationService.openSystemTranslationSettings()
                }
                .font(.system(size: 11.5))

                Spacer()

                Button(tr("取消", "Cancel")) {
                    onCancelClicked()
                }
            }
        }
        .padding(18)
        .frame(width: 420)
        .onAppear {
            configuration = TranslationSession.Configuration(
                source: pair.sourceLanguage,
                target: pair.targetLanguage
            )
        }
        .translationTask(configuration) { session in
            do {
                try await session.prepareTranslation()
                if linesToTranslate.isEmpty {
                    onCompleted(.success([]))
                    return
                }
                let translated = try await TranslationService.translateLines(linesToTranslate, using: session)
                onCompleted(.success(translated))
            } catch {
                onCompleted(.failure(error))
            }
        }
    }
}

@MainActor
private final class TranslationSessionHostWindowController {
    static let shared = TranslationSessionHostWindowController()

    private var hostWindow: NSWindow?
    private var activeContinuation: CheckedContinuation<[String], Error>?

    func runInteractivePrepareAndTranslate(
        pair: ResolvedTranslationPair,
        lines: [String]
    ) async throws -> [String] {
        cancelCurrentIfNeeded()

        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[String], Error>) in
            self.activeContinuation = cont

            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 420, height: 130),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            win.title = tr("Gecko 系统离线翻译语言包", "Gecko Apple Translation Setup")
            win.isReleasedWhenClosed = false
            // Sit above active SnipOverlayWindow (.statusBar + 10) & OCRFloatingPanel (.statusBar + 14) so Apple's download sheet is never occluded!
            win.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 18)
            win.center()

            let view = SystemTranslationHostView(
                pair: pair,
                linesToTranslate: lines,
                onCompleted: { [weak self] result in
                    Task { @MainActor in
                        self?.finish(with: result)
                    }
                },
                onCancelClicked: { [weak self] in
                    Task { @MainActor in
                        self?.finish(with: .failure(TranslationServiceError.downloadCancelledOrFailed(tr("已取消语言包准备", "Cancelled language pack download"))))
                    }
                }
            )
            win.contentView = NSHostingView(rootView: view)
            self.hostWindow = win

            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
        }
    }

    private func finish(with result: Result<[String], Error>) {
        let cont = activeContinuation
        activeContinuation = nil
        hostWindow?.contentView = nil
        hostWindow?.orderOut(nil)
        hostWindow?.close()
        hostWindow = nil
        cont?.resume(with: result)
    }

    private func cancelCurrentIfNeeded() {
        if let cont = activeContinuation {
            activeContinuation = nil
            hostWindow?.contentView = nil
            hostWindow?.orderOut(nil)
            hostWindow?.close()
            hostWindow = nil
            cont.resume(throwing: CancellationError())
        }
    }
}

// MARK: - Dual-Engine Translation Service (Apple TranslationSession Priority + OpenAI-Compatible LLM)

public enum TranslationService {
    /// Checks whether the requested language pair is `.installed`, `.needsDownload` (`.supported`), or `.unsupported` on this Mac.
    public static func checkAppleAvailability(for pair: ResolvedTranslationPair) async -> AppleLanguagePackState {
        let availability = LanguageAvailability()
        let status = await availability.status(from: pair.sourceLanguage, to: pair.targetLanguage)
        switch status {
        case .installed:
            return .installed
        case .supported:
            return .needsDownload
        case .unsupported:
            return .unsupported
        @unknown default:
            return .unsupported
        }
    }

    /// Translates paragraphs/lines while preserving 100% of original `\n` line breaks & list layout!
    static func translateLines(_ rawLines: [String], using session: TranslationSession) async throws -> [String] {
        var requests: [TranslationSession.Request] = []
        var nonEmptyIndices: [Int] = []

        for (idx, line) in rawLines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                requests.append(TranslationSession.Request(sourceText: line, clientIdentifier: "\(idx)"))
                nonEmptyIndices.append(idx)
            }
        }

        guard !requests.isEmpty else { return rawLines }
        let responses = try await session.translations(from: requests)

        var outputLines = rawLines
        for (reqOffset, resp) in responses.enumerated() {
            if let idStr = resp.clientIdentifier, let origIdx = Int(idStr), outputLines.indices.contains(origIdx) {
                outputLines[origIdx] = resp.targetText
            } else if reqOffset < nonEmptyIndices.count {
                outputLines[nonEmptyIndices[reqOffset]] = resp.targetText
            }
        }
        return outputLines
    }

    /// Translates immediately using an already-installed local Apple `TranslationSession` (no UI sheet needed on macOS 26+!).
    public static func translateWithInstalledApplePack(
        text: String,
        pair: ResolvedTranslationPair
    ) async throws -> TranslationOutput {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TranslationServiceError.emptyInput }

        let startNs = DispatchTime.now().uptimeNanoseconds
        let packState = await checkAppleAvailability(for: pair)
        switch packState {
        case .unsupported:
            throw TranslationServiceError.applePairUnsupported(pair)
        case .needsDownload:
            throw TranslationServiceError.applePackNotInstalled(pair)
        case .installed:
            break
        }

        let lines = text.components(separatedBy: "\n")
        let translatedLines: [String]

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let session = TranslationSession(installedSource: pair.sourceLanguage, target: pair.targetLanguage)
            translatedLines = try await translateLines(lines, using: session)
        } else {
            translatedLines = try await TranslationSessionHostWindowController.shared.runInteractivePrepareAndTranslate(
                pair: pair,
                lines: lines
            )
        }
        #else
        translatedLines = try await TranslationSessionHostWindowController.shared.runInteractivePrepareAndTranslate(
            pair: pair,
            lines: lines
        )
        #endif

        let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000)
        let joined = translatedLines.joined(separator: "\n")
        GeckoLogger.shared.log(
            "Apple TranslationSession 翻译完成: pair=\(pair.pairBadgeText), chars=\(joined.count), elapsed=\(elapsedMs)ms",
            level: .normal,
            category: "Translate"
        )
        return TranslationOutput(
            translatedText: joined,
            engineUsed: .appleTranslation,
            pair: pair,
            elapsedMs: elapsedMs
        )
    }

    /// Actively triggers Apple's native language-pack download sheet (`session.prepareTranslation()`),
    /// waits for the user/system to complete installation, and immediately translates the text!
    @MainActor
    public static func downloadApplePackAndTranslate(
        text: String,
        pair: ResolvedTranslationPair
    ) async throws -> TranslationOutput {
        let startNs = DispatchTime.now().uptimeNanoseconds
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : text.components(separatedBy: "\n")
        let translatedLines = try await TranslationSessionHostWindowController.shared.runInteractivePrepareAndTranslate(
            pair: pair,
            lines: lines
        )
        let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000)
        let joined = translatedLines.joined(separator: "\n")
        return TranslationOutput(
            translatedText: joined,
            engineUsed: .appleTranslation,
            pair: pair,
            elapsedMs: elapsedMs
        )
    }

    /// Opens macOS `System Settings → General → Language & Region` (where Translation Languages are managed).
    public static func openSystemTranslationSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.Localization-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.universalaccess"
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    // MARK: - Secondary Engine: OpenAI-Compatible Chat Completions Translation

    public static func buildLLMTranslationRequest(
        text: String,
        pair: ResolvedTranslationPair,
        config: OpenAICompatibleTranslationConfig,
        stream: Bool = false,
        disableReasoning: Bool = true
    ) throws -> URLRequest {
        guard config.isConfigured else {
            throw TranslationServiceError.llmNotConfigured
        }
        guard let url = OCRService.normalizeChatCompletionsURL(config.baseURL) else {
            throw TranslationServiceError.invalidLLMURL(config.baseURL)
        }

        let resolvedSystemPrompt = config.promptTemplate
            .replacingOccurrences(of: "{target_language}", with: pair.targetPromptLanguageName)
            .replacingOccurrences(of: "{source_language}", with: pair.sourceIdentifier)

        var body: [String: Any] = [
            "model": config.model.trimmingCharacters(in: .whitespacesAndNewlines),
            "temperature": 0.1,
            "messages": [
                ["role": "system", "content": resolvedSystemPrompt],
                ["role": "user", "content": text]
            ]
        ]
        if stream {
            body["stream"] = true
        }
        if disableReasoning {
            body["reasoning_effort"] = "none"
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let cleanKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanKey.isEmpty {
            request.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.withoutEscapingSlashes])
        return request
    }

    public static func translateWithLLM(
        text: String,
        pair: ResolvedTranslationPair,
        config: OpenAICompatibleTranslationConfig,
        onPartialText: (@Sendable (String) -> Void)? = nil
    ) async throws -> TranslationOutput {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw TranslationServiceError.emptyInput }

        let startNs = DispatchTime.now().uptimeNanoseconds
        let extracted: String
        do {
            extracted = try await OCRService.performStreamingOrJSONRequest(
                makeRequest: { stream, disableReasoning in
                    try buildLLMTranslationRequest(
                        text: text,
                        pair: pair,
                        config: config,
                        stream: stream,
                        disableReasoning: disableReasoning
                    )
                },
                customSession: nil,
                onPartialText: onPartialText
            )
        } catch let OCRServiceError.httpError(code, msg) {
            GeckoLogger.shared.log("LLM 翻译失败 (HTTP \(code)): \(msg)", level: .normal, category: "Translate")
            throw TranslationServiceError.llmHTTPError(code, String(msg.prefix(220)))
        } catch {
            GeckoLogger.shared.log("LLM 翻译失败: \(error.localizedDescription)", level: .normal, category: "Translate")
            throw error
        }

        guard !extracted.isEmpty else {
            throw TranslationServiceError.llmEmptyResponse
        }

        let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000)
        GeckoLogger.shared.log(
            "LLM 翻译完成: model=\(config.model), pair=\(pair.pairBadgeText), chars=\(extracted.count), elapsed=\(elapsedMs)ms",
            level: .normal,
            category: "Translate"
        )
        return TranslationOutput(
            translatedText: extracted,
            engineUsed: .openAICompatibleLLM,
            pair: pair,
            elapsedMs: elapsedMs
        )
    }
}
