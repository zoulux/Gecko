import AppKit
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

public struct WiFiQRInfo: Sendable, Equatable {
    public let ssid: String
    public let password: String

    public init(ssid: String, password: String) {
        self.ssid = ssid
        self.password = password
    }
}

public struct DetectedBarcodeItem: Sendable, Equatable, Identifiable {
    public let id: String
    public let payload: String
    public let symbologyRaw: String
    public let isQRCode: Bool
    public let normalizedBox: CGRect

    public init(
        payload: String,
        symbologyRaw: String,
        isQRCode: Bool,
        normalizedBox: CGRect = .zero
    ) {
        self.id = "\(symbologyRaw):\(payload)"
        self.payload = payload
        self.symbologyRaw = symbologyRaw
        self.isQRCode = isQRCode
        self.normalizedBox = normalizedBox
    }

    public var kindBadge: String {
        if let wifi = wifiInfo {
            return wifi.ssid.isEmpty ? tr("二维码 · Wi-Fi", "QR · Wi-Fi") : tr("二维码 · Wi-Fi (\(wifi.ssid))", "QR · Wi-Fi (\(wifi.ssid))")
        }
        if isQRCode {
            return tr("二维码", "QR Code")
        }
        let shortSym = symbologyRaw
            .replacingOccurrences(of: "VNBarcodeSymbology", with: "")
            .uppercased()
        return shortSym.isEmpty ? tr("条形码", "Barcode") : "\(tr("条形码", "Barcode")) · \(shortSym)"
    }

    /// Returns a safe browser/mail URL if `payload` represents an `http(s)://`, `mailto:`, or `www.` web link.
    public var openableURL: URL? {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n"), !trimmed.contains(" ") else {
            return nil
        }
        let candidate: String
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:") {
            candidate = trimmed
        } else if lower.hasPrefix("www.") && trimmed.count > 6 && trimmed.contains(".") {
            candidate = "https://" + trimmed
        } else {
            return nil
        }
        if let direct = URL(string: candidate), (direct.host != nil || lower.hasPrefix("mailto:")) {
            return direct
        }
        if let encoded = candidate.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let fallback = URL(string: encoded),
           fallback.host != nil {
            return fallback
        }
        return nil
    }

    /// Parses standard `WIFI:T:WPA;S:MySSID;P:MyPassword;;` QR payloads.
    public var wifiInfo: WiFiQRInfo? {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.uppercased().hasPrefix("WIFI:") else { return nil }
        let body = String(trimmed.dropFirst(5))
        var ssid = ""
        var password = ""
        var token = ""
        var escaped = false
        var fields: [String] = []
        for ch in body {
            if escaped {
                token.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == ";" {
                fields.append(token)
                token = ""
            } else {
                token.append(ch)
            }
        }
        if !token.isEmpty { fields.append(token) }
        for field in fields {
            if field.uppercased().hasPrefix("S:") {
                ssid = String(field.dropFirst(2))
            } else if field.uppercased().hasPrefix("P:") {
                password = String(field.dropFirst(2))
            }
        }
        guard !ssid.isEmpty || !password.isEmpty else { return nil }
        return WiFiQRInfo(ssid: ssid, password: password)
    }
}

public struct OCRRecognitionResult: Sendable, Equatable {
    public let text: String
    public let engineUsed: OCREngineType
    public let engineLabel: String
    public let elapsedMs: Int

    public init(text: String, engineUsed: OCREngineType, engineLabel: String, elapsedMs: Int) {
        self.text = text
        self.engineUsed = engineUsed
        self.engineLabel = engineLabel
        self.elapsedMs = elapsedMs
    }
}

public struct OpenAICompatibleOCRConfig: Sendable, Equatable {
    public var baseURL: String
    public var apiKey: String
    public var model: String
    public var prompt: String

    public init(baseURL: String, apiKey: String, model: String, prompt: String) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.prompt = prompt
    }
}

public enum OCRServiceError: LocalizedError {
    case imageEncodingFailed
    case llmNotConfigured
    case invalidBaseURL(String)
    case scriptExecutionFailed(String)
    case httpError(statusCode: Int, message: String)
    case emptyLLMResponse

    public var errorDescription: String? {
        switch self {
        case .imageEncodingFailed:
            return tr("图片编码失败。", "Failed to encode image.")
        case .llmNotConfigured:
            return tr(
                "尚未配置 OpenAI 兼容大模型接口（请在「首选项 → 高级」中填写 Base URL 与 Model，云端接口还需填写 API Key）。",
                "OpenAI-compatible LLM endpoint is not configured (set Base URL and Model in Preferences → Advanced; cloud APIs also require an API Key)."
            )
        case .invalidBaseURL(let raw):
            return "无效的 Base URL: \(raw)"
        case .scriptExecutionFailed(let detail):
            return "Swift Vision 脚本执行失败: \(detail)"
        case .httpError(let code, let msg):
            return "LLM 接口请求失败 (HTTP \(code)): \(msg)"
        case .emptyLLMResponse:
            return "大模型返回内容为空。"
        }
    }
}

public enum OCRService {

    /// Normalizes user-supplied OpenAI-compatible base URL into full `/chat/completions` endpoint.
    /// Supports inputs like:
    /// - `https://api.openai.com` -> `https://api.openai.com/v1/chat/completions`
    /// - `https://api.openai.com/v1` -> `https://api.openai.com/v1/chat/completions`
    /// - `https://qianfan.baidubce.com/v2` -> `https://qianfan.baidubce.com/v2/chat/completions`
    /// - `https://example.com/v1/chat/completions` -> unchanged
    public static func normalizeChatCompletionsURL(_ rawBaseURL: String) -> URL? {
        var trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

        if trimmed.hasSuffix("/chat/completions") {
            return URL(string: trimmed)
        }

        guard let parsed = URL(string: trimmed), parsed.scheme != nil, parsed.host != nil else {
            return nil
        }

        if parsed.path.isEmpty || parsed.path == "/" {
            return URL(string: trimmed + "/v1/chat/completions")
        } else {
            return URL(string: trimmed + "/chat/completions")
        }
    }

    /// Merges soft line breaks while preserving intentional double-newline paragraph breaks.
    public static func mergeSoftLineBreaks(_ input: String) -> String {
        let normalized = input.replacingOccurrences(of: "\r\n", with: "\n")
        let paragraphs = normalized.components(separatedBy: "\n\n")
        let mergedParagraphs = paragraphs.map { para -> String in
            let lines = para
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard var acc = lines.first else { return "" }
            for line in lines.dropFirst() {
                if let lastChar = acc.last, let firstChar = line.first,
                   lastChar.isASCII && firstChar.isASCII && !lastChar.isWhitespace {
                    acc += " " + line
                } else {
                    acc += line
                }
            }
            return acc
        }
        return mergedParagraphs.joined(separator: "\n\n")
    }

    @MainActor
    public static func recognize(
        cgImage: CGImage,
        preferredEngine: OCREngineType? = nil,
        prefs: AppPreferences = .shared,
        onPartialText: (@Sendable (String) -> Void)? = nil
    ) async throws -> OCRRecognitionResult {
        let engine = preferredEngine ?? prefs.ocrPrimaryEngine
        GeckoLogger.shared.log("开始 OCR 识别: engine=\(engine.rawValue), image=\(cgImage.width)x\(cgImage.height)px", level: .normal, category: "OCR")
        do {
            let result: OCRRecognitionResult
            switch engine {
            case .systemVision:
                let langs = prefs.ocrVisionLanguages
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                let customScript = prefs.ocrCustomVisionScriptPath.trimmingCharacters(in: .whitespacesAndNewlines)
                result = try await recognizeWithVision(
                    cgImage: cgImage,
                    languages: langs.isEmpty ? ["zh-Hans", "zh-Hant", "en-US"] : langs,
                    customScriptPath: customScript.isEmpty ? nil : PathFormatter.expandTilde(customScript)
                )

            case .openAICompatibleLLM:
                guard prefs.isLLMConfigured else {
                    throw OCRServiceError.llmNotConfigured
                }
                let cfg = OpenAICompatibleOCRConfig(
                    baseURL: prefs.ocrLLMBaseURL,
                    apiKey: prefs.ocrLLMAPIKey,
                    model: prefs.ocrLLMModel,
                    prompt: prefs.ocrLLMPrompt
                )
                let bypassProxy = AppPreferences.isLocalOrLANEndpoint(cfg.baseURL)
                GeckoLogger.shared.log(
                    "请求 OpenAI 兼容接口: url=\(cfg.baseURL), model=\(cfg.model), directNoProxy=\(bypassProxy)",
                    level: .normal,
                    category: "OCR"
                )
                result = try await recognizeWithOpenAILLM(
                    cgImage: cgImage,
                    config: cfg,
                    urlSession: nil,
                    onPartialText: onPartialText
                )
            }
            GeckoLogger.shared.log("OCR 完成: \(result.engineLabel), 耗时 \(result.elapsedMs)ms, 识别 \(result.text.count) 字", level: .normal, category: "OCR")
            return result
        } catch {
            GeckoLogger.shared.log("OCR 识别失败 (\(engine.rawValue)): \(error.localizedDescription)", level: .normal, category: "OCR")
            throw error
        }
    }

    // MARK: - 1. System Vision Engine (Swift Script / Compiled Helper / Native Vision)

    public static func recognizeWithVision(
        cgImage: CGImage,
        languages: [String] = ["zh-Hans", "zh-Hant", "en-US"],
        customScriptPath: String? = nil
    ) async throws -> OCRRecognitionResult {
        let start = DispatchTime.now()

        // Priority A: User specified an external Swift OCR script path in Preferences
        if let scriptPath = customScriptPath, !scriptPath.isEmpty {
            let text = try await runVisionSubprocess(
                executable: "/usr/bin/env",
                argumentsPrefix: ["swift", scriptPath],
                cgImage: cgImage,
                languages: languages
            )
            let ms = Int((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
            return OCRRecognitionResult(
                text: text,
                engineUsed: .systemVision,
                engineLabel: "Swift Vision 脚本 (自定义)",
                elapsedMs: ms
            )
        }

        // Priority B: Bundled precompiled `vision_ocr` helper built directly from `scripts/vision_ocr.swift`
        if let bundledExecURL = Bundle.main.executableURL?
            .deletingLastPathComponent()
            .appendingPathComponent("vision_ocr"),
           FileManager.default.isExecutableFile(atPath: bundledExecURL.path) {
            let text = try await runVisionSubprocess(
                executable: bundledExecURL.path,
                argumentsPrefix: [],
                cgImage: cgImage,
                languages: languages
            )
            let ms = Int((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
            return OCRRecognitionResult(
                text: text,
                engineUsed: .systemVision,
                engineLabel: "系统 Vision (vision_ocr.swift)",
                elapsedMs: ms
            )
        }

        // Priority C: Direct in-process Apple Vision (identical algorithm to scripts/vision_ocr.swift, used in `swift run`/`swift test`)
        let text = try await Task.detached(priority: .userInitiated) {
            try performInProcessVision(cgImage: cgImage, languages: languages)
        }.value
        let ms = Int((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
        return OCRRecognitionResult(
            text: text,
            engineUsed: .systemVision,
            engineLabel: "系统 Vision",
            elapsedMs: ms
        )
    }

    private static func runVisionSubprocess(
        executable: String,
        argumentsPrefix: [String],
        cgImage: CGImage,
        languages: [String]
    ) async throws -> String {
        guard let pngData = encodePNG(cgImage) else {
            throw OCRServiceError.imageEncodingFailed
        }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("gecko_ocr_\(UUID().uuidString).png")
        try pngData.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        return try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            var args = argumentsPrefix
            args.append(tempURL.path)
            if !languages.isEmpty {
                args.append("--langs")
                args.append(languages.joined(separator: ","))
            }
            process.arguments = args

            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe

            try process.run()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            if process.terminationStatus != 0 {
                let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Exit \(process.terminationStatus)"
                throw OCRServiceError.scriptExecutionFailed(errMsg)
            }

            let output = String(data: outData, encoding: .utf8) ?? ""
            return output.trimmingCharacters(in: .newlines)
        }.value
    }

    private static func performInProcessVision(cgImage: CGImage, languages: [String]) throws -> String {
        struct Block {
            let text: String
            let x: Double
            let y: Double
            let width: Double
            let height: Double
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        let blocks: [Block] = (request.results ?? []).compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            let box = obs.boundingBox
            return Block(
                text: top.string,
                x: Double(box.origin.x),
                y: Double(box.origin.y),
                width: Double(box.size.width),
                height: Double(box.size.height)
            )
        }

        guard !blocks.isEmpty else { return "" }

        let sortedByTop = blocks.sorted { a, b in
            let aMidY = a.y + a.height * 0.5
            let bMidY = b.y + b.height * 0.5
            let avgH = max(0.008, (a.height + b.height) * 0.5)
            if abs(aMidY - bMidY) <= avgH * 0.55 {
                return a.x < b.x
            }
            return aMidY > bMidY
        }

        var lines: [[Block]] = []
        for block in sortedByTop {
            let blockMidY = block.y + block.height * 0.5
            if var lastLine = lines.last, let anchor = lastLine.first {
                let anchorMidY = anchor.y + anchor.height * 0.5
                let tolerance = max(anchor.height, block.height) * 0.58
                if abs(blockMidY - anchorMidY) <= tolerance {
                    lastLine.append(block)
                    lines[lines.count - 1] = lastLine
                    continue
                }
            }
            lines.append([block])
        }

        return lines.map { lineBlocks in
            let ordered = lineBlocks.sorted { $0.x < $1.x }
            var lineText = ""
            var prevRight: Double?
            for item in ordered {
                if let right = prevRight, (item.x - right) > max(item.height * 0.35, 0.01) {
                    lineText += " "
                }
                lineText += item.text
                prevRight = item.x + item.width
            }
            return lineText
        }.joined(separator: "\n")
    }

    // MARK: - 2. OpenAI-Compatible Multimodal LLM Engine (SSE Streaming + Thinking Suppression + Local Proxy Bypass)

    /// Direct proxy-free session for `localhost` / `127.0.0.1` / `.local` / RFC1918 LAN LLM servers (Ollama, LM Studio, vLLM),
    /// avoiding corporate PAC lookup stalls while setting a generous 120s per-chunk idle timeout.
    private static let directLocalSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.connectionProxyDictionary = [:]
        cfg.timeoutIntervalForRequest = 120
        cfg.timeoutIntervalForResource = 300
        return URLSession(configuration: cfg)
    }()

    /// Standard session for external cloud LLM endpoints with 120s per-chunk idle timeout.
    private static let cloudLLMSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 120
        cfg.timeoutIntervalForResource = 300
        return URLSession(configuration: cfg)
    }()

    public static func session(for endpoint: URL) -> URLSession {
        AppPreferences.isLocalOrLANEndpoint(endpoint.absoluteString) ? directLocalSession : cloudLLMSession
    }

    /// Encodes `cgImage` for Vision LLM inference:
    /// - Normal screenshots (`<= 2048px` and `PNG <= 900KB`) stay lossless PNG so 12pt Retina text remains razor-sharp.
    /// - Oversized 5K / stitched long screenshots (`> 2048px`) or heavy photo-background PNGs (`> 900KB`) are smoothly
    ///   capped at `2048px` and encoded as high-clarity JPEG (`0.90`) on white backing to speed up ViT vision prefill.
    public static func prepareVisionImage(_ cgImage: CGImage, maxDimension: Int = 2048) -> (data: Data, mimeType: String)? {
        let srcW = cgImage.width
        let srcH = cgImage.height
        let longest = max(srcW, srcH)

        if longest <= maxDimension, let png = encodePNG(cgImage), png.count <= 900_000 {
            return (png, "image/png")
        }

        let scale = longest > maxDimension ? (Double(maxDimension) / Double(longest)) : 1.0
        let dstW = max(1, Int(round(Double(srcW) * scale)))
        let dstH = max(1, Int(round(Double(srcH) * scale)))
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: dstW,
            height: dstH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            if let png = encodePNG(cgImage) {
                return (png, "image/png")
            }
            return nil
        }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: dstW, height: dstH))
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
        guard let scaledImage = ctx.makeImage() else { return nil }

        let jpegData = NSMutableData()
        if let dest = CGImageDestinationCreateWithData(
            jpegData as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) {
            let opts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.90]
            CGImageDestinationAddImage(dest, scaledImage, opts as CFDictionary)
            if CGImageDestinationFinalize(dest) {
                return (jpegData as Data, "image/jpeg")
            }
        }
        if let png = encodePNG(scaledImage) {
            return (png, "image/png")
        }
        return nil
    }

    public static func buildOpenAIRequest(
        cgImage: CGImage,
        config: OpenAICompatibleOCRConfig,
        stream: Bool = false,
        disableReasoning: Bool = true
    ) throws -> URLRequest {
        guard let endpoint = normalizeChatCompletionsURL(config.baseURL) else {
            throw OCRServiceError.invalidBaseURL(config.baseURL)
        }
        guard let encoded = prepareVisionImage(cgImage) else {
            throw OCRServiceError.imageEncodingFailed
        }

        let base64Image = encoded.data.base64EncodedString()
        let promptText = config.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "请准确识别图片中的所有文字，保持原有换行与段落结构，不要输出任何额外解释。"
            : config.prompt

        var body: [String: Any] = [
            "model": config.model.trimmingCharacters(in: .whitespacesAndNewlines),
            "temperature": 0.1,
            "messages": [
                [
                    "role": "user",
                    "content": [
                        [
                            "type": "text",
                            "text": promptText
                        ],
                        [
                            "type": "image_url",
                            "image_url": [
                                "url": "data:\(encoded.mimeType);base64,\(base64Image)"
                            ]
                        ]
                    ]
                ]
            ]
        ]
        if stream {
            body["stream"] = true
        }
        if disableReasoning {
            body["reasoning_effort"] = "none"
        }

        var request = URLRequest(url: endpoint)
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

    /// Parses a single SSE line (`data: {...}` or `data: [DONE]`) from an OpenAI-compatible `/chat/completions` stream.
    public static func parseOpenAISSELine(_ rawLine: String) -> (contentDelta: String?, isDone: Bool, errorMessage: String?) {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else {
            return (nil, false, nil)
        }
        let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" {
            return (nil, true, nil)
        }
        guard let data = payload.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, false, nil)
        }
        if let errObj = root["error"] as? [String: Any],
           let errMsg = errObj["message"] as? String {
            return (nil, false, errMsg)
        }
        guard let choices = root["choices"] as? [[String: Any]],
              let first = choices.first else {
            return (nil, false, nil)
        }
        if let delta = first["delta"] as? [String: Any] {
            if let str = delta["content"] as? String, !str.isEmpty {
                return (str, false, nil)
            }
            if let arr = delta["content"] as? [[String: Any]] {
                let combined = arr.compactMap { $0["text"] as? String }.joined()
                if !combined.isEmpty {
                    return (combined, false, nil)
                }
            }
        }
        return (nil, false, nil)
    }

    public static func parseOpenAIChatResponse(_ data: Data) throws -> String {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw OCRServiceError.emptyLLMResponse
        }

        if let errObj = root["error"] as? [String: Any],
           let errMsg = errObj["message"] as? String {
            throw OCRServiceError.httpError(statusCode: 400, message: errMsg)
        }

        guard let choices = root["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            throw OCRServiceError.emptyLLMResponse
        }

        if let contentStr = message["content"] as? String {
            return stripOptionalCodeFence(contentStr.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        if let contentArr = message["content"] as? [[String: Any]] {
            let combined = contentArr.compactMap { $0["text"] as? String }.joined(separator: "\n")
            return stripOptionalCodeFence(combined.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        // Some thinking models return `content: null` when max_tokens was exhausted by reasoning
        if message["content"] is NSNull {
            return ""
        }

        throw OCRServiceError.emptyLLMResponse
    }

    /// Executes an OpenAI-compatible request with chunk-level SSE streaming (resetting idle timeout on every token
    /// and streaming partial output live to UI), while automatically falling back to standard JSON if the server
    /// returns `application/json`, and retrying once without `reasoning_effort` if a strict endpoint returns HTTP 400/422.
    static func performStreamingOrJSONRequest(
        makeRequest: (_ stream: Bool, _ disableReasoning: Bool) throws -> URLRequest,
        customSession: URLSession? = nil,
        onPartialText: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        do {
            let req = try makeRequest(true, true)
            let targetSession = customSession ?? session(for: req.url!)
            return try await executeSingleAttempt(request: req, session: targetSession, onPartialText: onPartialText)
        } catch let OCRServiceError.httpError(code, _) where code == 400 || code == 422 {
            // Transparently retry without `reasoning_effort` for strict cloud OpenAI-compatible servers
            let fallbackReq = try makeRequest(true, false)
            let targetSession = customSession ?? session(for: fallbackReq.url!)
            return try await executeSingleAttempt(request: fallbackReq, session: targetSession, onPartialText: onPartialText)
        }
    }

    private static func executeSingleAttempt(
        request: URLRequest,
        session: URLSession,
        onPartialText: (@Sendable (String) -> Void)?
    ) async throws -> String {
        let streamer = SSEChunkStreamDelegate(onPartialText: onPartialText)
        return try await streamer.run(request: request, in: session)
    }

    public static func recognizeWithOpenAILLM(
        cgImage: CGImage,
        config: OpenAICompatibleOCRConfig,
        urlSession: URLSession? = nil,
        onPartialText: (@Sendable (String) -> Void)? = nil
    ) async throws -> OCRRecognitionResult {
        let start = DispatchTime.now()
        let recognized = try await performStreamingOrJSONRequest(
            makeRequest: { stream, disableReasoning in
                try buildOpenAIRequest(
                    cgImage: cgImage,
                    config: config,
                    stream: stream,
                    disableReasoning: disableReasoning
                )
            },
            customSession: urlSession,
            onPartialText: onPartialText
        )
        let ms = Int((DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000)
        return OCRRecognitionResult(
            text: recognized,
            engineUsed: .openAICompatibleLLM,
            engineLabel: "LLM (\(config.model))",
            elapsedMs: ms
        )
    }

    /// Lightweight connectivity check for Preferences "测试接口连通性" button (supports local thinking models & proxy bypass).
    public static func testLLMConnection(config: OpenAICompatibleOCRConfig) async throws -> String {
        guard let endpoint = normalizeChatCompletionsURL(config.baseURL) else {
            throw OCRServiceError.invalidBaseURL(config.baseURL)
        }
        let targetSession = session(for: endpoint)
        let cleanKey = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        func makePingRequest(disableReasoning: Bool) throws -> URLRequest {
            var body: [String: Any] = [
                "model": config.model.trimmingCharacters(in: .whitespacesAndNewlines),
                "max_tokens": 64,
                "messages": [
                    ["role": "user", "content": "Reply with OK"]
                ]
            ]
            if disableReasoning {
                body["reasoning_effort"] = "none"
            }
            var req = URLRequest(url: endpoint)
            req.httpMethod = "POST"
            req.timeoutInterval = 45
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if !cleanKey.isEmpty {
                req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
            }
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            return req
        }

        var (data, response) = try await targetSession.data(for: try makePingRequest(disableReasoning: true))
        if let http = response as? HTTPURLResponse, (http.statusCode == 400 || http.statusCode == 422) {
            (data, response) = try await targetSession.data(for: try makePingRequest(disableReasoning: false))
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
                .flatMap { ($0["error"] as? [String: Any])?["message"] as? String }
                ?? String(data: data, encoding: .utf8)
                ?? "HTTP \(http.statusCode)"
            throw OCRServiceError.httpError(statusCode: http.statusCode, message: msg)
        }
        let reply = (try? parseOpenAIChatResponse(data)) ?? ""
        return reply.isEmpty ? tr("连接成功 (HTTP 200)", "Connected (HTTP 200)") : tr("连接成功: \(reply)", "Connected: \(reply)")
    }

    public static func encodePNG(_ cgImage: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    static func stripOptionalCodeFence(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        if lines.count >= 2,
           let first = lines.first?.trimmingCharacters(in: .whitespaces),
           let last = lines.last?.trimmingCharacters(in: .whitespaces),
           first.hasPrefix("```"),
           last == "```" {
            lines.removeFirst()
            lines.removeLast()
            return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    // MARK: - 3. Offline Multi-Stage QR Code & Barcode Detection (Apple Vision + Quiet-Zone & Dark-Mode Fallback)

    public static func detectBarcodes(in cgImage: CGImage) async -> [DetectedBarcodeItem] {
        await Task.detached(priority: .userInitiated) {
            detectBarcodesSync(in: cgImage)
        }.value
    }

    /// Detects one or multiple QR codes / 2D codes / 1D barcodes in `cgImage` sorted top-to-bottom, left-to-right.
    /// Automatically recovers tightly-cropped QR codes missing their white quiet-zone border as well as dark-mode (white-on-black) QR codes.
    public static func detectBarcodesSync(in cgImage: CGImage) -> [DetectedBarcodeItem] {
        // Stage 1: Direct fast Vision barcode scan (~2-4ms)
        let direct = performVisionAndCIBarcodeScan(on: cgImage, useCIFallback: false)
        if !direct.isEmpty {
            return direct
        }

        // Stage 2: Tightly-cropped selection missing 4-module white quiet zone (or tiny <180px thumbnail)
        if let paddedWhite = makeQuietZonePaddedImage(from: cgImage, invertColors: false) {
            let paddedHits = performVisionAndCIBarcodeScan(on: paddedWhite, useCIFallback: true)
            if !paddedHits.isEmpty {
                return paddedHits
            }
        }

        // Stage 3: Dark-mode / terminal inverted QR code (white modules on dark background)
        if let paddedInverted = makeQuietZonePaddedImage(from: cgImage, invertColors: true) {
            let invertedHits = performVisionAndCIBarcodeScan(on: paddedInverted, useCIFallback: true)
            if !invertedHits.isEmpty {
                return invertedHits
            }
        }

        return []
    }

    private static func performVisionAndCIBarcodeScan(on cgImage: CGImage, useCIFallback: Bool) -> [DetectedBarcodeItem] {
        var rawItems: [DetectedBarcodeItem] = []

        let request = VNDetectBarcodesRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try? handler.perform([request])

        for obs in (request.results ?? []) {
            guard let payload = obs.payloadStringValue?.trimmingCharacters(in: .newlines),
                  !payload.isEmpty else { continue }
            let sym = obs.symbology
            let isQR = (sym == .qr || sym == .microQR || sym == .aztec || sym == .dataMatrix)
            rawItems.append(
                DetectedBarcodeItem(
                    payload: payload,
                    symbologyRaw: sym.rawValue,
                    isQRCode: isQR,
                    normalizedBox: obs.boundingBox
                )
            )
        }

        if rawItems.isEmpty && useCIFallback,
           let detector = CIDetector(
               ofType: CIDetectorTypeQRCode,
               context: nil,
               options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
           ) {
            let ciImg = CIImage(cgImage: cgImage)
            let w = max(1.0, CGFloat(cgImage.width))
            let h = max(1.0, CGFloat(cgImage.height))
            for feature in detector.features(in: ciImg) {
                guard let qr = feature as? CIQRCodeFeature,
                      let payload = qr.messageString?.trimmingCharacters(in: .newlines),
                      !payload.isEmpty else { continue }
                let normBox = CGRect(
                    x: qr.bounds.minX / w,
                    y: qr.bounds.minY / h,
                    width: qr.bounds.width / w,
                    height: qr.bounds.height / h
                )
                rawItems.append(
                    DetectedBarcodeItem(
                        payload: payload,
                        symbologyRaw: VNBarcodeSymbology.qr.rawValue,
                        isQRCode: true,
                        normalizedBox: normBox
                    )
                )
            }
        }

        guard !rawItems.isEmpty else { return [] }

        // Sort visually top-to-bottom (Vision normalized Y is bottom-left: larger midY = higher), then left-to-right
        let sorted = rawItems.sorted { a, b in
            let dy = abs(a.normalizedBox.midY - b.normalizedBox.midY)
            if dy <= 0.08 {
                return a.normalizedBox.minX < b.normalizedBox.minX
            }
            return a.normalizedBox.midY > b.normalizedBox.midY
        }

        // Deduplicate identical payloads while preserving visual order
        var seenPayloads = Set<String>()
        var unique: [DetectedBarcodeItem] = []
        for item in sorted {
            if seenPayloads.insert(item.payload).inserted {
                unique.append(item)
            }
        }
        return unique
    }

    private static func makeQuietZonePaddedImage(from source: CGImage, invertColors: Bool) -> CGImage? {
        var workingImage = source
        if invertColors {
            let ci = CIImage(cgImage: source)
            if let filter = CIFilter(name: "CIColorInvert") {
                filter.setValue(ci, forKey: kCIInputImageKey)
                if let out = filter.outputImage,
                   let inverted = CIContext(options: nil).createCGImage(out, from: out.extent) {
                    workingImage = inverted
                }
            }
        }

        // Upscale tiny QR thumbnails (< 200px) with nearest-neighbor so module edges remain crisp
        let scale: Int = (min(workingImage.width, workingImage.height) < 200) ? 2 : 1
        let drawW = workingImage.width * scale
        let drawH = workingImage.height * scale
        let margin = max(28, min(drawW, drawH) / 6)
        let totalW = drawW + margin * 2
        let totalH = drawH + margin * 2

        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: totalW,
            height: totalH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))
        ctx.interpolationQuality = (scale > 1) ? .none : .medium
        ctx.draw(workingImage, in: CGRect(x: margin, y: margin, width: drawW, height: drawH))
        return ctx.makeImage()
    }
}

// MARK: - Chunk-Safe UTF-8 SSE & JSON URLSession Streamer

/// Streams OpenAI-compatible `text/event-stream` responses chunk-by-chunk (splitting strictly on `0x0A` newline bytes
/// so multi-byte UTF-8 Chinese characters split across TCP packets are 100% preserved), while transparently handling
/// non-streaming `application/json` responses and HTTP error payloads.
private final class SSEChunkStreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let onPartialText: (@Sendable (String) -> Void)?
    private var continuation: CheckedContinuation<String, Error>?
    private var httpResponse: HTTPURLResponse?
    private var isEventStream = false
    private var rawData = Data()
    private var lineBuffer = Data()
    private var accumulatedText = ""
    private var sawAnySSEDataLine = false
    private var streamErrorMsg: String?
    private var isFinished = false

    init(onPartialText: (@Sendable (String) -> Void)?) {
        self.onPartialText = onPartialText
    }

    func run(request: URLRequest, in baseSession: URLSession) async throws -> String {
        // Create a lightweight delegate-bound session sharing `baseSession.configuration` (including proxy bypass & idle timeouts)
        let delegateSession = URLSession(configuration: baseSession.configuration, delegate: self, delegateQueue: nil)
        let task = delegateSession.dataTask(with: request)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
                lock.lock()
                self.continuation = cont
                lock.unlock()
                task.resume()
                delegateSession.finishTasksAndInvalidate()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        if let http = response as? HTTPURLResponse {
            self.httpResponse = http
            let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            self.isEventStream = (200...299).contains(http.statusCode) && ct.contains("text/event-stream")
        }
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        var partialSnapshot: String?
        lock.lock()
        rawData.append(data)
        if isEventStream {
            lineBuffer.append(data)
            while let nlIndex = lineBuffer.firstIndex(of: 0x0A) {
                let lineData = lineBuffer.subdata(in: 0..<nlIndex)
                lineBuffer.removeSubrange(0...nlIndex)
                if let line = String(data: lineData, encoding: .utf8) {
                    if line.trimmingCharacters(in: .whitespaces).hasPrefix("data:") {
                        sawAnySSEDataLine = true
                    }
                    let parsed = OCRService.parseOpenAISSELine(line)
                    if let err = parsed.errorMessage {
                        streamErrorMsg = err
                    }
                    if let delta = parsed.contentDelta, !delta.isEmpty {
                        accumulatedText += delta
                        partialSnapshot = accumulatedText
                    }
                }
            }
        }
        lock.unlock()

        if let snap = partialSnapshot {
            onPartialText?(snap)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        let cont = continuation
        continuation = nil

        // Flush any trailing line without newline in SSE mode
        if isEventStream && !lineBuffer.isEmpty, let trailingLine = String(data: lineBuffer, encoding: .utf8) {
            if trailingLine.trimmingCharacters(in: .whitespaces).hasPrefix("data:") {
                sawAnySSEDataLine = true
            }
            let parsed = OCRService.parseOpenAISSELine(trailingLine)
            if let err = parsed.errorMessage { streamErrorMsg = err }
            if let delta = parsed.contentDelta, !delta.isEmpty { accumulatedText += delta }
            lineBuffer.removeAll()
        }

        let http = httpResponse
        let collectedData = rawData
        let wasSSE = isEventStream && sawAnySSEDataLine
        let finalAccumulated = accumulatedText
        let sseErr = streamErrorMsg
        lock.unlock()

        if let error = error {
            cont?.resume(throwing: error)
            return
        }

        if let http = http, !(200...299).contains(http.statusCode) {
            let rawMsg = (try? JSONSerialization.jsonObject(with: collectedData) as? [String: Any])
                .flatMap { ($0["error"] as? [String: Any])?["message"] as? String }
                ?? String(data: collectedData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? "HTTP \(http.statusCode)"
            cont?.resume(throwing: OCRServiceError.httpError(statusCode: http.statusCode, message: String(rawMsg.prefix(300))))
            return
        }

        if let sseErr = sseErr {
            cont?.resume(throwing: OCRServiceError.httpError(statusCode: 400, message: sseErr))
            return
        }

        if wasSSE {
            let cleaned = OCRService.stripOptionalCodeFence(finalAccumulated.trimmingCharacters(in: .whitespacesAndNewlines))
            cont?.resume(returning: cleaned)
            return
        }

        // Fallback: Server returned standard `application/json` even though `"stream": true` was requested
        do {
            let parsed = try OCRService.parseOpenAIChatResponse(collectedData)
            if !parsed.isEmpty {
                onPartialText?(parsed)
            }
            cont?.resume(returning: parsed)
        } catch {
            cont?.resume(throwing: error)
        }
    }
}
