import AppKit
import Carbon
import SwiftUI

// MARK: - ViewModel

@MainActor
public final class OCRResultViewModel: ObservableObject {
    @Published public var recognizedText: String = ""
    @Published public var statusText: String = tr("正在识别...", "Recognizing...")
    @Published public var isLoading: Bool = true
    @Published public var isStreamingOCR: Bool = false
    @Published public var errorMessage: String?
    @Published public var currentEngine: OCREngineType = .systemVision
    @Published public var toastText: String?
    @Published public var isLineMerged: Bool = false
    @Published public var detectedBarcodes: [DetectedBarcodeItem] = []

    // Translation states (Swift TranslationSession priority + OpenAI-compatible LLM)
    @Published public var isTranslationVisible: Bool = false
    @Published public var isTranslating: Bool = false
    @Published public var isStreamingTranslation: Bool = false
    @Published public var translatedText: String = ""
    @Published public var translationStatusBadge: String = ""
    @Published public var translationErrorMessage: String?
    @Published public var missingApplePackPair: ResolvedTranslationPair?
    @Published public var translationDirection: TranslationDirectionOption = .auto
    @Published public var translationEngine: TranslationEngineType = .appleTranslation
    @Published public var activeResolvedPair: ResolvedTranslationPair?

    public private(set) var cgImage: CGImage
    private var originalRawText: String = ""
    private var activeTask: Task<Void, Never>?
    private var activeTranslationTask: Task<Void, Never>?
    private var ocrRunID: UInt64 = 0
    private var translationRunID: UInt64 = 0

    public var onPinText: ((String) -> Void)?
    public var onOpenOCRPreferences: (() -> Void)?
    public var onClosePanel: (() -> Void)?
    public var onRequestPanelExpand: ((Bool) -> Void)?

    public init(cgImage: CGImage) {
        self.cgImage = cgImage
        self.currentEngine = AppPreferences.shared.ocrPrimaryEngine
        self.translationEngine = AppPreferences.shared.config.translationPrimaryEngine
        self.translationDirection = AppPreferences.shared.config.translationDefaultDirection
    }

    public func updateImageAndRecognize(_ newImage: CGImage, preferredEngine: OCREngineType? = nil) {
        self.cgImage = newImage
        closeTranslationPane()
        runOCR(engine: preferredEngine)
    }

    public func runOCR(engine: OCREngineType? = nil) {
        activeTask?.cancel()
        ocrRunID &+= 1
        let runID = ocrRunID
        let targetEngine = engine ?? AppPreferences.shared.ocrPrimaryEngine
        self.currentEngine = targetEngine
        self.recognizedText = ""
        self.detectedBarcodes = []
        self.isLoading = true
        self.isStreamingOCR = false
        self.errorMessage = nil
        self.isLineMerged = false
        self.statusText = (targetEngine == .systemVision)
            ? tr("系统 Vision 识别中...", "Apple Vision recognizing...")
            : tr("LLM (\(AppPreferences.shared.ocrLLMModel)) 识别中...", "LLM (\(AppPreferences.shared.ocrLLMModel)) recognizing...")

        let imageSnapshot = self.cgImage
        activeTask = Task { @MainActor in
            // 1. Run local offline QR / Barcode detection immediately (~3ms) so QR cards appear at the top without waiting for LLM!
            async let barcodeJob = OCRService.detectBarcodes(in: imageSnapshot)
            let barcodes = await barcodeJob
            guard !Task.isCancelled, self.ocrRunID == runID else { return }
            self.detectedBarcodes = barcodes
            if barcodes.count >= 2 {
                self.onRequestPanelExpand?(true)
            }

            // 2. If user selected LLM engine on a pure QR image with zero text needed, still attempt OCR gracefully,
            //    or run the configured OCR engine to extract any accompanying text below the QR card.
            do {
                let result = try await OCRService.recognize(
                    cgImage: imageSnapshot,
                    preferredEngine: targetEngine,
                    onPartialText: { [weak self] partial in
                        Task { @MainActor [weak self] in
                            guard let self = self,
                                  self.ocrRunID == runID,
                                  self.isLoading || self.isStreamingOCR else { return }
                            self.recognizedText = partial
                            self.isLoading = false
                            self.isStreamingOCR = true
                            self.statusText = tr("流式输出中 (\(partial.count) 字)...", "Streaming (\(partial.count) chars)...")
                        }
                    }
                )
                guard !Task.isCancelled, self.ocrRunID == runID else { return }
                self.originalRawText = result.text
                self.recognizedText = result.text
                self.isLoading = false
                self.isStreamingOCR = false
                let charCount = result.text.count
                let shortEngine = (result.engineUsed == .systemVision) ? "Vision" : AppPreferences.shared.ocrLLMModel
                if !self.detectedBarcodes.isEmpty && !result.text.isEmpty {
                    self.onRequestPanelExpand?(true)
                }
                self.statusText = tr(
                    "\(shortEngine) · \(result.elapsedMs)ms · \(charCount)字",
                    "\(shortEngine) · \(result.elapsedMs)ms · \(charCount) chars"
                )

                if result.text.isEmpty {
                    if !self.detectedBarcodes.isEmpty {
                        if AppPreferences.shared.ocrAutoCopyResult {
                            self.copyAllBarcodesToClipboard(autoCopied: true)
                        }
                    } else {
                        self.showToast(tr("未检测到文字或二维码", "No text or QR code detected"))
                    }
                } else if AppPreferences.shared.ocrAutoCopyResult {
                    self.copyToClipboard(autoCopied: true)
                }
            } catch {
                guard !Task.isCancelled, self.ocrRunID == runID else { return }
                self.isLoading = false
                self.isStreamingOCR = false
                // If QR codes were already decoded locally (e.g. when LLM endpoint isn't configured), keep the QR result usable!
                if !self.detectedBarcodes.isEmpty {
                    self.errorMessage = nil
                    self.statusText = tr(
                        "已识别 \(self.detectedBarcodes.count) 个二维码",
                        "\(self.detectedBarcodes.count) QR code(s) decoded"
                    )
                    if AppPreferences.shared.ocrAutoCopyResult {
                        self.copyAllBarcodesToClipboard(autoCopied: true)
                    }
                } else {
                    self.errorMessage = error.localizedDescription
                    self.statusText = tr("识别失败", "OCR Failed")
                }
            }
        }
    }

    public func cancelRunningTask() {
        ocrRunID &+= 1
        translationRunID &+= 1
        activeTask?.cancel()
        activeTask = nil
        activeTranslationTask?.cancel()
        activeTranslationTask = nil
        if isLoading || isStreamingOCR {
            isLoading = false
            isStreamingOCR = false
            statusText = tr("已取消", "Cancelled")
        }
        if isTranslating || isStreamingTranslation {
            isTranslating = false
            isStreamingTranslation = false
        }
    }

    // MARK: - Dual-Engine Translation (Apple TranslationSession Priority + OpenAI LLM)

    public func toggleOrRunTranslation() {
        guard !effectivePrimaryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if !isTranslationVisible {
            translationEngine = AppPreferences.shared.config.translationPrimaryEngine
            translationDirection = AppPreferences.shared.config.translationDefaultDirection
            isTranslationVisible = true
            onRequestPanelExpand?(true)
            runTranslation()
        } else {
            runTranslation()
        }
    }

    public func closeTranslationPane() {
        translationRunID &+= 1
        activeTranslationTask?.cancel()
        activeTranslationTask = nil
        isTranslating = false
        isStreamingTranslation = false
        isTranslationVisible = false
        missingApplePackPair = nil
        translationErrorMessage = nil
    }

    public func runTranslation(forceDownloadApplePack: Bool = false) {
        let sourceText = effectivePrimaryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sourceText.isEmpty else { return }

        activeTranslationTask?.cancel()
        translationRunID &+= 1
        let tRunID = translationRunID
        isTranslationVisible = true
        isTranslating = true
        isStreamingTranslation = false
        translatedText = ""
        translationErrorMessage = nil
        missingApplePackPair = nil

        let pair = TranslationLanguageDetector.resolvePair(for: sourceText, direction: translationDirection)
        self.activeResolvedPair = pair
        let chosenEngine = self.translationEngine
        self.translationStatusBadge = forceDownloadApplePack
            ? tr("正在等待系统下载语言包 (\(pair.pairBadgeText))...", "Downloading language pack (\(pair.pairBadgeText))...")
            : tr("正在翻译 (\(pair.pairBadgeText))...", "Translating (\(pair.pairBadgeText))...")

        activeTranslationTask = Task { @MainActor in
            do {
                let output: TranslationOutput
                switch chosenEngine {
                case .appleTranslation:
                    if forceDownloadApplePack {
                        output = try await TranslationService.downloadApplePackAndTranslate(text: sourceText, pair: pair)
                    } else {
                        output = try await TranslationService.translateWithInstalledApplePack(text: sourceText, pair: pair)
                    }
                case .openAICompatibleLLM:
                    let llmCfg = AppPreferences.shared.effectiveTranslationLLMConfig
                    output = try await TranslationService.translateWithLLM(
                        text: sourceText,
                        pair: pair,
                        config: llmCfg,
                        onPartialText: { [weak self] partial in
                            Task { @MainActor [weak self] in
                                guard let self = self,
                                      self.translationRunID == tRunID,
                                      self.isTranslating || self.isStreamingTranslation else { return }
                                self.translatedText = partial
                                self.isTranslating = false
                                self.isStreamingTranslation = true
                            }
                        }
                    )
                }

                guard !Task.isCancelled, self.translationRunID == tRunID else { return }
                self.translatedText = output.translatedText
                self.isTranslating = false
                self.isStreamingTranslation = false
                self.translationStatusBadge = "\(output.pair.pairBadgeText) · \(output.engineUsed.shortBadgeName) · \(output.elapsedMs)ms"
            } catch let err as TranslationServiceError {
                guard !Task.isCancelled, self.translationRunID == tRunID else { return }
                self.isTranslating = false
                self.isStreamingTranslation = false
                if case .applePackNotInstalled(let missingPair) = err {
                    self.missingApplePackPair = missingPair
                    self.translationStatusBadge = missingPair.pairBadgeText
                } else {
                    self.translationErrorMessage = err.localizedDescription
                    self.translationStatusBadge = tr("翻译未完成", "Translation failed")
                }
            } catch {
                guard !Task.isCancelled, self.translationRunID == tRunID else { return }
                self.isTranslating = false
                self.isStreamingTranslation = false
                self.translationErrorMessage = error.localizedDescription
                self.translationStatusBadge = tr("翻译未完成", "Translation failed")
            }
        }
    }

    public func copyTranslationToClipboard() {
        guard !translatedText.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(translatedText, forType: .string)
        showToast(tr("✓ 已复制译文", "✓ Translation copied"))
    }

    public var effectivePrimaryText: String {
        if !recognizedText.isEmpty {
            return recognizedText
        }
        return detectedBarcodes.map(\.payload).joined(separator: "\n")
    }

    public func copyToClipboard(autoCopied: Bool = false) {
        let target = effectivePrimaryText
        guard !target.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(target, forType: .string)
        showToast(autoCopied ? tr("✓ 已自动复制", "✓ Auto-copied") : tr("✓ 已复制全文", "✓ Copied all"))
    }

    public func copyBarcode(_ item: DetectedBarcodeItem) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(item.payload, forType: .string)
        showToast(tr("✓ 已复制二维码内容", "✓ QR content copied"))
    }

    public func copyWifiPassword(_ password: String) {
        guard !password.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(password, forType: .string)
        showToast(tr("✓ 已复制 Wi-Fi 密码", "✓ Wi-Fi password copied"))
    }

    public func copyAllBarcodesToClipboard(autoCopied: Bool = false) {
        let joined = detectedBarcodes.map(\.payload).joined(separator: "\n")
        guard !joined.isEmpty else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(joined, forType: .string)
        if autoCopied {
            showToast(tr("✓ 已自动复制二维码", "✓ QR auto-copied"))
        } else {
            showToast(tr("✓ 已复制全部二维码", "✓ All QR codes copied"))
        }
    }

    public func openBarcodeURL(_ url: URL) {
        NSWorkspace.shared.open(url)
        showToast(tr("✓ 已在浏览器中打开", "✓ Opened in browser"))
    }

    public func toggleMergeLineBreaks() {
        guard !recognizedText.isEmpty else { return }
        if isLineMerged {
            recognizedText = originalRawText
            isLineMerged = false
            showToast(tr("已还原原始换行", "Line breaks restored"))
        } else {
            originalRawText = recognizedText
            recognizedText = OCRService.mergeSoftLineBreaks(recognizedText)
            isLineMerged = true
            showToast(tr("已合并多余换行", "Soft line breaks merged"))
        }
    }

    private func showToast(_ msg: String) {
        toastText = msg
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if self.toastText == msg {
                self.toastText = nil
            }
        }
    }
}

// MARK: - Custom Dark HUD NSTextView (Matches Snipaste Dark Overlay Aesthetic)

struct DarkHUDTextEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.scrollerStyle = .overlay

        let textView = NSTextView()
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = false
        textView.drawsBackground = false
        let editorFont = AppPreferences.shared.uiNSFont(scale: 1.04, weight: .regular)
        textView.font = editorFont
        textView.textColor = NSColor(srgbRed: 0.94, green: 0.96, blue: 0.98, alpha: 1.0)
        textView.insertionPointColor = NSColor(srgbRed: 0.22, green: 0.74, blue: 0.98, alpha: 1.0)
        textView.selectedTextAttributes = [
            .backgroundColor: NSColor(srgbRed: 0.094, green: 0.627, blue: 0.984, alpha: 0.38),
            .foregroundColor: NSColor.white
        ]
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 340, height: CGFloat.greatestFiniteMagnitude)

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4.0
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = [
            .font: editorFont,
            .foregroundColor: NSColor(srgbRed: 0.94, green: 0.96, blue: 0.98, alpha: 1.0),
            .paragraphStyle: paragraph
        ]

        textView.delegate = context.coordinator
        textView.string = text
        scrollView.documentView = textView
        context.coordinator.textView = textView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        guard let tv = context.coordinator.textView else { return }
        if tv.string != text {
            let selectedRanges = tv.selectedRanges
            tv.string = text
            // Re-apply comfortable line spacing
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 4.0
            let editorFont = AppPreferences.shared.uiNSFont(scale: 1.04, weight: .regular)
            tv.textStorage?.addAttributes(
                [
                    .font: editorFont,
                    .foregroundColor: NSColor(srgbRed: 0.94, green: 0.96, blue: 0.98, alpha: 1.0),
                    .paragraphStyle: paragraph
                ],
                range: NSRange(location: 0, length: (text as NSString).length)
            )
            if let firstRange = selectedRanges.first?.rangeValue,
               firstRange.location + firstRange.length <= (text as NSString).length {
                tv.setSelectedRange(firstRange)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: DarkHUDTextEditor
        weak var textView: NSTextView?

        init(_ parent: DarkHUDTextEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
        }
    }
}

// MARK: - Sleek Dark HUD Side-Card View

struct OCRSideCardView: View {
    @ObservedObject var vm: OCRResultViewModel
    @ObservedObject var prefs = AppPreferences.shared

    private let cardBg = Color(red: 0.125, green: 0.135, blue: 0.16).opacity(0.96)
    private let editorBg = Color(red: 0.075, green: 0.082, blue: 0.10).opacity(0.88)
    private let accentCyan = Color(red: 0.15, green: 0.68, blue: 1.0)

    private var headerTitle: String {
        if !vm.detectedBarcodes.isEmpty {
            if vm.recognizedText.isEmpty && !vm.isLoading && !vm.isStreamingOCR {
                return tr("二维码识别", "QR Code")
            }
            return tr("二维码与文字识别", "QR & OCR")
        }
        return tr("文字识别", "OCR")
    }

    private var isPureBarcodeWithoutText: Bool {
        !vm.detectedBarcodes.isEmpty && vm.recognizedText.isEmpty && !vm.isLoading && !vm.isStreamingOCR && vm.errorMessage == nil
    }

    var body: some View {
        VStack(spacing: 0) {
            // 1. Minimalist Draggable HUD Header
            HStack(spacing: 8) {
                Text(headerTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))

                if let toast = vm.toastText {
                    Text(toast)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Color(red: 0.38, green: 0.94, blue: 0.60))
                        .lineLimit(1)
                } else if vm.isStreamingOCR {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini).colorScheme(.dark)
                        Text(vm.statusText)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(Color(red: 0.40, green: 0.86, blue: 1.0))
                            .lineLimit(1)
                    }
                } else if !vm.isLoading && vm.errorMessage == nil {
                    if !vm.detectedBarcodes.isEmpty && !vm.recognizedText.isEmpty {
                        Text(tr("\(vm.detectedBarcodes.count)码 · \(vm.recognizedText.count)字", "\(vm.detectedBarcodes.count) QR · \(vm.recognizedText.count) chars"))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.white.opacity(0.45))
                    } else if !vm.detectedBarcodes.isEmpty {
                        Text(tr("\(vm.detectedBarcodes.count) 个二维码", "\(vm.detectedBarcodes.count) QR"))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(Color(red: 0.40, green: 0.86, blue: 1.0))
                    } else if !vm.recognizedText.isEmpty {
                        Text(tr("\(vm.recognizedText.count) 字", "\(vm.recognizedText.count) chars"))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.white.opacity(0.45))
                    }
                }

                Spacer()

                Button {
                    vm.cancelRunningTask()
                    vm.onClosePanel?()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white.opacity(0.65))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tr("关闭 (Esc)", "Close (Esc)"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            // 1.5 Top-Priority QR Code / Barcode Result Card(s)
            if !vm.detectedBarcodes.isEmpty {
                barcodeCardsSection
                    .padding(.horizontal, 10)
                    .padding(.bottom, 7)
            }

            // 2. Editor Body (Dark Frosted Inner Well — gracefully compacts when screenshot is purely a QR code with no extra text)
            if isPureBarcodeWithoutText {
                Spacer(minLength: 0)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(editorBg)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(Color.white.opacity(0.08), lineWidth: 1)
                        )

                    DarkHUDTextEditor(text: $vm.recognizedText)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                        .opacity(vm.isLoading ? 0.25 : 1.0)

                    if vm.isLoading {
                        VStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.regular)
                                .colorScheme(.dark)
                            Text(vm.statusText)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(.white.opacity(0.82))
                            Button(tr("取消", "Cancel")) {
                                vm.cancelRunningTask()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.55))
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 14)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.black.opacity(0.65))
                        )
                    } else if let err = vm.errorMessage {
                        VStack(spacing: 8) {
                            Text(err)
                                .font(.system(size: 12))
                                .foregroundColor(.white.opacity(0.85))
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 12)
                            hudSecondaryButton(tr("重试", "Retry"), icon: "arrow.clockwise") {
                                vm.runOCR()
                            }
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.72)))
                        .padding(12)
                    } else if vm.recognizedText.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: "doc.text.magnifyingglass")
                                .font(.system(size: 22))
                                .foregroundColor(.white.opacity(0.35))
                            Text(tr("选区内未检测到文字或二维码", "No recognizable text or QR code in selection"))
                                .font(.system(size: 12))
                                .foregroundColor(.white.opacity(0.5))
                        }
                    }
                }
                .padding(.horizontal, 10)
            }

            // 2.5 Optional Collapsible Translation Result Pane (Auto ZH ⇄ EN, Apple TranslationSession + LLM)
            if vm.isTranslationVisible {
                translationPaneView
                    .padding(.horizontal, 10)
                    .padding(.top, 7)
            }

            // 3. Sleek Bottom Action Toolbar
            HStack(spacing: 6) {
                hudSecondaryButton(
                    vm.isLineMerged ? tr("还原换行", "Restore lines") : tr("合并换行", "Merge lines"),
                    icon: vm.isLineMerged ? "arrow.uturn.backward" : "paragraph",
                    disabled: vm.isLoading || vm.isStreamingOCR || vm.recognizedText.isEmpty
                ) {
                    vm.toggleMergeLineBreaks()
                }

                hudSecondaryButton(
                    tr("翻译", "Translate"),
                    icon: "character.bubble",
                    isActive: vm.isTranslationVisible,
                    disabled: (vm.isLoading && vm.detectedBarcodes.isEmpty) || vm.isStreamingOCR || vm.effectivePrimaryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ) {
                    vm.toggleOrRunTranslation()
                }

                hudSecondaryButton(
                    tr("贴图", "Pin"),
                    icon: "pin.fill",
                    disabled: (vm.isLoading && vm.detectedBarcodes.isEmpty) || vm.isStreamingOCR || vm.effectivePrimaryText.isEmpty
                ) {
                    let targetText = (vm.isTranslationVisible && !vm.translatedText.isEmpty) ? vm.translatedText : vm.effectivePrimaryText
                    guard !targetText.isEmpty else { return }
                    vm.onPinText?(targetText)
                }

                Spacer()

                Button {
                    vm.copyToClipboard(autoCopied: false)
                } label: {
                    Text(vm.isTranslationVisible ? tr("复制原文", "Copy Source") : tr("复制", "Copy"))
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .foregroundColor(.white)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(((vm.isLoading && vm.detectedBarcodes.isEmpty) || vm.isStreamingOCR || vm.effectivePrimaryText.isEmpty) ? Color.white.opacity(0.12) : accentCyan)
                        )
                }
                .buttonStyle(.plain)
                .disabled((vm.isLoading && vm.detectedBarcodes.isEmpty) || vm.isStreamingOCR || vm.effectivePrimaryText.isEmpty)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
        }
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(cardBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.white.opacity(0.16), lineWidth: 1)
                )
        )
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Top-Priority QR / Barcode List Section

    @ViewBuilder
    private var barcodeCardsSection: some View {
        let multi = vm.detectedBarcodes.count > 1
        VStack(alignment: .leading, spacing: 6) {
            if multi {
                HStack(spacing: 6) {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color(red: 0.42, green: 0.88, blue: 1.0))
                    Text(tr("检测到 \(vm.detectedBarcodes.count) 个二维码 / 条码", "Detected \(vm.detectedBarcodes.count) QR / Barcodes"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white.opacity(0.86))
                    Spacer()
                    Button {
                        vm.copyAllBarcodesToClipboard(autoCopied: false)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 9.5))
                            Text(tr("全部复制", "Copy All"))
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .foregroundColor(Color(red: 0.45, green: 0.88, blue: 1.0))
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.cyan.opacity(0.15)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 2)
            }

            if vm.detectedBarcodes.count <= 2 && !isPureBarcodeWithoutText {
                VStack(spacing: 6) {
                    ForEach(Array(vm.detectedBarcodes.enumerated()), id: \.element.id) { idx, item in
                        barcodeItemCard(item, index: multi ? (idx + 1) : nil)
                    }
                }
            } else if isPureBarcodeWithoutText {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 7) {
                        ForEach(Array(vm.detectedBarcodes.enumerated()), id: \.element.id) { idx, item in
                            barcodeItemCard(item, index: multi ? (idx + 1) : nil, lineLimit: 6)
                        }
                    }
                }
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 6) {
                        ForEach(Array(vm.detectedBarcodes.enumerated()), id: \.element.id) { idx, item in
                            barcodeItemCard(item, index: multi ? (idx + 1) : nil)
                        }
                    }
                }
                .frame(maxHeight: 165)
            }
        }
    }

    private func barcodeItemCard(_ item: DetectedBarcodeItem, index: Int?, lineLimit: Int = 3) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: item.isQRCode ? "qrcode" : "barcode")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(Color(red: 0.42, green: 0.88, blue: 1.0))

                if let idx = index {
                    Text("#\(idx)")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundColor(Color(red: 0.42, green: 0.88, blue: 1.0))
                }

                Text(item.kindBadge)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white.opacity(0.88))
                    .lineLimit(1)

                Spacer()

                if let wifi = item.wifiInfo, !wifi.password.isEmpty {
                    Button {
                        vm.copyWifiPassword(wifi.password)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "key.fill")
                                .font(.system(size: 9.5))
                            Text(tr("复制密码", "Copy Key"))
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .foregroundColor(.white)
                        .background(RoundedRectangle(cornerRadius: 4.5).fill(Color.white.opacity(0.13)))
                    }
                    .buttonStyle(.plain)
                }

                if let url = item.openableURL {
                    Button {
                        vm.openBarcodeURL(url)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 10, weight: .semibold))
                            Text(tr("打开链接", "Open Link"))
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .foregroundColor(.white)
                        .background(RoundedRectangle(cornerRadius: 4.5).fill(accentCyan))
                    }
                    .buttonStyle(.plain)
                    .help(url.absoluteString)
                }

                Button {
                    vm.copyBarcode(item)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 9.5))
                        Text(tr("复制", "Copy"))
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3)
                    .foregroundColor(.white.opacity(0.92))
                    .background(
                        RoundedRectangle(cornerRadius: 4.5)
                            .fill(item.openableURL == nil ? accentCyan.opacity(0.88) : Color.white.opacity(0.13))
                    )
                }
                .buttonStyle(.plain)
            }

            Text(item.payload)
                .font(.system(size: 11.5, design: item.openableURL != nil ? .monospaced : .default))
                .foregroundColor(item.openableURL != nil ? Color(red: 0.56, green: 0.90, blue: 1.0) : .white.opacity(0.93))
                .lineLimit(lineLimit)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(item.payload)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(Color(red: 0.08, green: 0.14, blue: 0.19).opacity(0.92))
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(Color.cyan.opacity(0.28), lineWidth: 1)
                )
        )
    }

    private var translationPaneView: some View {
        VStack(spacing: 5) {
            // Translation Pane Header: Direction Picker + Engine Picker + Copy Translation + Collapse
            HStack(spacing: 6) {
                Menu {
                    ForEach(TranslationDirectionOption.allCases, id: \.self) { dir in
                        Button {
                            vm.translationDirection = dir
                            vm.runTranslation()
                        } label: {
                            HStack {
                                Text(dir.displayName)
                                if vm.translationDirection == dir { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: 9.5, weight: .bold))
                        Text(vm.activeResolvedPair?.pairBadgeText ?? vm.translationDirection.compactLabel)
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundColor(.white.opacity(0.90))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.10)))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(tr("切换翻译方向 (默认自动检测并译为当前应用显示语言)", "Switch translation direction (Auto Detect translates into current app display language)"))

                Menu {
                    ForEach(TranslationEngineType.allCases, id: \.self) { eng in
                        Button {
                            vm.translationEngine = eng
                            vm.runTranslation()
                        } label: {
                            HStack {
                                Text(eng.displayName)
                                if vm.translationEngine == eng { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    Text(vm.translationEngine.shortBadgeName)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(Color(red: 0.45, green: 0.85, blue: 1.0))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.cyan.opacity(0.14)))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(tr("切换翻译引擎：系统离线 TranslationSession 或 OpenAI 兼容 LLM", "Switch translation engine: Apple TranslationSession or LLM"))

                Spacer()

                if !vm.translatedText.isEmpty && !vm.isTranslating {
                    Button {
                        vm.copyTranslationToClipboard()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10))
                            Text(tr("复制译文", "Copy"))
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .foregroundColor(.white)
                        .background(RoundedRectangle(cornerRadius: 4).fill(accentCyan.opacity(0.85)))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    vm.closeTranslationPane()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.55))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .help(tr("收起译文栏", "Collapse translation"))
            }

            // Translation Body Well
            ZStack {
                RoundedRectangle(cornerRadius: 7)
                    .fill(editorBg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(Color.cyan.opacity(0.18), lineWidth: 1)
                    )

                if let missingPair = vm.missingApplePackPair {
                    VStack(spacing: 8) {
                        Text(tr("本地尚未安装「\(missingPair.pairBadgeText)」系统离线翻译语言包", "Local Apple Translation pack (\(missingPair.pairBadgeText)) is not installed"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.white.opacity(0.88))
                            .multilineTextAlignment(.center)

                        HStack(spacing: 8) {
                            Button {
                                vm.runTranslation(forceDownloadApplePack: true)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.system(size: 11))
                                    Text(tr("触发安装并等待翻译", "Install & Translate"))
                                        .font(.system(size: 11.5, weight: .semibold))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .foregroundColor(.white)
                                .background(RoundedRectangle(cornerRadius: 5).fill(accentCyan))
                            }
                            .buttonStyle(.plain)

                            hudSecondaryButton(tr("系统设置", "System Settings"), icon: "gearshape") {
                                TranslationService.openSystemTranslationSettings()
                            }

                            if prefs.effectiveTranslationLLMConfig.isConfigured {
                                hudSecondaryButton(tr("用 LLM 翻译", "Use LLM"), icon: "sparkles") {
                                    vm.translationEngine = .openAICompatibleLLM
                                    vm.runTranslation()
                                }
                            }
                        }
                    }
                    .padding(10)
                } else if let tErr = vm.translationErrorMessage {
                    VStack(spacing: 7) {
                        Text(tErr)
                            .font(.system(size: 11.5))
                            .foregroundColor(.white.opacity(0.82))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 10)
                        HStack(spacing: 8) {
                            hudSecondaryButton(tr("重试", "Retry"), icon: "arrow.clockwise") {
                                vm.runTranslation()
                            }
                            if vm.translationEngine == .appleTranslation && prefs.effectiveTranslationLLMConfig.isConfigured {
                                hudSecondaryButton(tr("改用 LLM", "Switch to LLM"), icon: "sparkles") {
                                    vm.translationEngine = .openAICompatibleLLM
                                    vm.runTranslation()
                                }
                            }
                        }
                    }
                    .padding(10)
                } else {
                    DarkHUDTextEditor(text: $vm.translatedText)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                        .opacity(vm.isTranslating ? 0.28 : 1.0)

                    if vm.isTranslating {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small).colorScheme(.dark)
                            Text(vm.translationStatusBadge)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(.white.opacity(0.85))
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.black.opacity(0.68)))
                    }
                }
            }
            .frame(minHeight: 118, maxHeight: 165)
        }
    }

    private func hudSecondaryButton(
        _ title: String,
        icon: String,
        isActive: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
            }
            .padding(.horizontal, 8.5)
            .padding(.vertical, 5)
            .foregroundColor(disabled ? .white.opacity(0.28) : (isActive ? Color(red: 0.40, green: 0.86, blue: 1.0) : .white.opacity(0.88)))
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isActive ? Color.cyan.opacity(0.18) : Color.white.opacity(disabled ? 0.04 : 0.10))
            )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

// MARK: - Borderless Floating HUD Panel

final class OCRFloatingPanel: NSPanel {
    var onEscapePressed: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscapePressed?()
    }

    override func keyDown(with event: NSEvent) {
        if Int(event.keyCode) == kVK_Escape {
            onEscapePressed?()
            return
        }
        super.keyDown(with: event)
    }
}

// MARK: - Window Controller (Right-Side Docked to Snip Selection or Pin)

@MainActor
public final class OCRResultWindowController {
    public static let shared = OCRResultWindowController()

    public var visibleWindowNumber: Int? {
        guard let p = panel, p.isVisible, p.windowNumber > 0 else { return nil }
        return p.windowNumber
    }

    private var panel: OCRFloatingPanel?
    private var viewModel: OCRResultViewModel?
    public private(set) var isAttachedToActiveSnip: Bool = false

    public var onPinTextRequested: ((String) -> Void)?
    public var onOpenOCRSettingsRequested: (() -> Void)?
    public var onReturnFocusToSnip: (() -> Void)?

    private init() {}

    public var isVisible: Bool {
        panel?.isVisible ?? false
    }

    /// Presents or updates the OCR side-card docked directly to the right of `anchorRect`.
    /// When `duringSnip == true`, the screenshot overlay remains open and this panel sits above it at `.screenSaver + 3`!
    public func present(
        for cgImage: CGImage,
        anchorRect: NSRect? = nil,
        duringSnip: Bool = false,
        preferredEngine: OCREngineType? = nil
    ) {
        self.isAttachedToActiveSnip = duringSnip

        let targetFrame = computeDockedFrame(anchorRect: anchorRect, duringSnip: duringSnip)

        if let existingPanel = panel, let existingVM = viewModel {
            existingPanel.level = duringSnip
                ? NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 14)
                : NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
            existingPanel.setFrame(targetFrame, display: true, animate: false)
            existingPanel.makeKeyAndOrderFront(nil)
            existingVM.updateImageAndRecognize(cgImage, preferredEngine: preferredEngine)
            return
        }

        let vm = OCRResultViewModel(cgImage: cgImage)
        vm.onRequestPanelExpand = { [weak self] expand in
            guard let self = self, expand, let activePanel = self.panel else { return }
            let cur = activePanel.frame
            guard cur.height < 445 else { return }
            let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: cur.midX, y: cur.midY)) }) ?? NSScreen.main
            let vFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let newH = min(vFrame.height - 24, max(cur.height, 455))
            let newY = max(vFrame.minY + 8, cur.maxY - newH)
            activePanel.setFrame(NSRect(x: cur.minX, y: newY, width: max(cur.width, 385), height: newH), display: true, animate: true)
        }
        vm.onPinText = { [weak self] text in
            self?.dismiss()
            self?.onPinTextRequested?(text)
        }
        vm.onOpenOCRPreferences = { [weak self] in
            // If currently in fullscreen snipping, exit or lower so Preferences window is visible!
            self?.onOpenOCRSettingsRequested?()
        }
        vm.onClosePanel = { [weak self] in
            let wasSnip = self?.isAttachedToActiveSnip ?? false
            self?.dismiss()
            if wasSnip {
                self?.onReturnFocusToSnip?()
            }
        }
        self.viewModel = vm

        let hostingView = NSHostingView(rootView: OCRSideCardView(vm: vm))

        let newPanel = OCRFloatingPanel(
            contentRect: targetFrame,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.isMovableByWindowBackground = true
        newPanel.minSize = NSSize(width: 300, height: 220)
        newPanel.level = duringSnip
            ? NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 14)
            : NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 2)
        newPanel.isReleasedWhenClosed = false
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        newPanel.contentView = hostingView
        newPanel.onEscapePressed = { [weak vm] in
            vm?.onClosePanel?()
        }

        NSApp.activate(ignoringOtherApps: true)
        newPanel.makeKeyAndOrderFront(nil)
        self.panel = newPanel

        vm.runOCR(engine: preferredEngine)
    }

    /// Follows the selection box smoothly on its right side if the user drags/resizes the selection while OCR is open!
    public func repositionAlongsideSnipSelection(_ selectionGlobalRect: NSRect) {
        guard isAttachedToActiveSnip, let activePanel = panel, activePanel.isVisible else { return }
        let updatedFrame = computeDockedFrame(
            anchorRect: selectionGlobalRect,
            duringSnip: true,
            preferredSize: activePanel.frame.size
        )
        activePanel.setFrame(updatedFrame, display: true)
    }

    public func dismissIfAttachedToSnip() {
        guard isAttachedToActiveSnip else { return }
        dismiss()
    }

    public func dismiss() {
        viewModel?.cancelRunningTask()
        panel?.contentView = nil
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        viewModel = nil
        isAttachedToActiveSnip = false
    }

    /// Docks the OCR side-card 12pt to the right of `anchorRect`, top-aligned with `anchorRect.maxY`!
    private func computeDockedFrame(
        anchorRect: NSRect?,
        duringSnip: Bool,
        preferredSize: NSSize? = nil
    ) -> NSRect {
        let gap: CGFloat = 12.0
        let width: CGFloat = preferredSize?.width ?? 368.0

        guard let anchor = anchorRect else {
            let sFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let h: CGFloat = preferredSize?.height ?? 310.0
            return NSRect(
                x: round(sFrame.midX - width * 0.5),
                y: round(sFrame.midY - h * 0.5),
                width: width,
                height: h
            )
        }

        // Pick the display owning the right edge (or center) of the selection
        let ownerScreen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: anchor.midX, y: anchor.midY)) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let bounds = duringSnip
            ? (ownerScreen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900))
            : (ownerScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900))

        // Match selection height naturally within comfortable [260 ... 460] range!
        let height: CGFloat = preferredSize?.height ?? min(460.0, max(268.0, round(anchor.height)))

        // 1. Default: right of selection box (`anchor.maxX + 12`), top edge flush with `anchor.maxY`!
        var x = anchor.maxX + gap
        var y = anchor.maxY - height

        // Check if there is room on the current screen (or an adjacent right-side monitor!)
        let candidateRightEdge = x + width
        let fitsOnAnyMonitorToRight = NSScreen.screens.contains { scr in
            scr.frame.minX <= x + 20 && candidateRightEdge <= scr.frame.maxX - 6
        }

        if candidateRightEdge > bounds.maxX - 8 && !fitsOnAnyMonitorToRight {
            // Try left side of selection box if selection is pushed against the right edge of the monitor
            if anchor.minX - width - gap >= bounds.minX + 8 {
                x = anchor.minX - width - gap
            } else {
                // Full-width selection fallback: pin inside the right edge, above the bottom toolbar!
                x = bounds.maxX - width - 12
                y = max(bounds.minY + 58, min(bounds.maxY - height - 12, anchor.maxY - height - 8))
            }
        }

        // Clamp Y within monitor vertical bounds
        let activeScreenForX = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: x + 20, y: anchor.midY)) }) ?? ownerScreen
        if let vBounds = duringSnip ? activeScreenForX?.frame : activeScreenForX?.visibleFrame {
            y = max(vBounds.minY + 10, min(vBounds.maxY - height - 10, y))
        }

        return NSRect(x: round(x), y: round(y), width: round(width), height: round(height))
    }
}
