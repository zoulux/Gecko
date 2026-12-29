import AppKit
import AVFoundation
import Carbon
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
@testable import GeckoCore

private var passedChecks = 0

func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #file, line: Int = #line) {
    if !condition() {
        fputs("❌ [FAIL] \(message) (\(file):\(line))\n", stderr)
        exit(1)
    }
    passedChecks += 1
}

func makeTestImage(width: Int, height: Int, text: String?) -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

    if let text = text {
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 42, weight: .bold),
            .foregroundColor: NSColor.black
        ]
        (text as NSString).draw(at: NSPoint(x: 28, y: 44), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }
    return ctx.makeImage()!
}

@MainActor
func runAllTests() async throws {
    // 1. Multi-monitor & Retina Coordinate Mapping
    do {
        let primaryH: CGFloat = 1080
        let cgRect = CGRect(x: 1920, y: -200, width: 640, height: 360)
        let appKitRect = CoordinateConverter.cgRectToAppKit(cgRect, primaryHeight: primaryH)
        expect(appKitRect.origin.x == 1920, "Secondary monitor X preserved")
        expect(appKitRect.origin.y == 920, "Secondary monitor Y converted to AppKit bottom-left")
        expect(CoordinateConverter.appKitRectToCG(appKitRect, primaryHeight: primaryH) == cgRect, "Round-trip CG <-> AppKit")

        let screenFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let topLeftSel = NSRect(x: 0, y: 850, width: 100, height: 50)
        let crop = CoordinateConverter.pixelCropRect(for: topLeftSel, in: screenFrame, imagePixelWidth: 2880, imagePixelHeight: 1800)
        expect(crop == CGRect(x: 0, y: 0, width: 200, height: 100), "Retina 2x top-left pixel crop exact match")
        print("✅ [PASS] 1/6 多显示器与 Retina 2x 坐标映射测试")
    }

    // 2. Color Accuracy & Magnifier RGB/HEX Formatting
    do {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: 4,
            height: 4,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )!
        ctx.setFillColor(red: 24.0 / 255.0, green: 160.0 / 255.0, blue: 251.0 / 255.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let cg = ctx.makeImage()!
        let buf = NormalizedPixelBuffer(cgImage: cg)
        let px = buf.pixelAt(x: 1, y: 1)
        expect(abs(Int(px.r) - 24) <= 1 && abs(Int(px.g) - 160) <= 1 && abs(Int(px.b) - 251) <= 1, "No BGRA R/B channel swap")

        let tmpCfg = FileManager.default.temporaryDirectory.appendingPathComponent("gecko_t2_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpCfg) }
        let prefs = AppPreferences(customConfigURL: tmpCfg)
        let exact = PixelRGB(r: 24, g: 160, b: 251)

        prefs.config.colorFormat = .rgb
        expect(prefs.formatPixelColor(exact) == "24, 160, 251", "RGB format")
        prefs.config.colorFormat = .hex
        prefs.config.hexUppercase = false
        prefs.config.hideHexHash = false
        expect(prefs.formatPixelColor(exact) == "#18a0fb", "Lowercase HEX with #")
        prefs.config.hexUppercase = true
        expect(prefs.formatPixelColor(exact) == "#18A0FB", "Uppercase HEX with #")
        prefs.config.hideHexHash = true
        expect(prefs.formatPixelColor(exact) == "18A0FB", "Uppercase HEX without #")
        print("✅ [PASS] 2/6 像素缓冲区通道精度与放大镜 RGB/HEX 格式化测试")
    }

    // 3. Annotated YAML Configuration File (~/.gecko/config.yaml) & $yyyy-MM-dd_HH-mm-ss$ Pattern Expansion
    do {
        let tmpCfg = FileManager.default.temporaryDirectory.appendingPathComponent("gecko_t3_\(UUID().uuidString).yaml")
        defer { try? FileManager.default.removeItem(at: tmpCfg) }

        let prefs = AppPreferences(customConfigURL: tmpCfg)
        prefs.config.borderWidth = 6
        prefs.config.ocrLLMModel = "qwen-vl-max"
        prefs.config.themeColorHex = "#18A0FB"
        prefs.config.snipHotkey = HotkeyBinding.fromYAMLString("Ctrl+Cmd+A")!
        prefs.config.logLevel = .debug
        prefs.persistToDisk()

        let yamlStr = try String(contentsOf: tmpCfg, encoding: .utf8)
        expect(yamlStr.contains("# Gecko 配置文件 (YAML 格式)"), "YAML file includes header comments")
        expect(yamlStr.contains("#   - \"off\"") && yamlStr.contains("#   - \"debug\""), "YAML file documents enum options in comments")
        expect(yamlStr.contains("borderWidth: 6"), "YAML file stores borderWidth")
        expect(yamlStr.contains("ocrLLMModel: \"qwen-vl-max\""), "YAML file stores ocrLLMModel")
        expect(yamlStr.contains("snipHotkey: \"Ctrl+Cmd+A\""), "YAML file stores human-readable shortcut string")

        // Verify reload preserves hex `#` inside quotes AND handles user-added inline trailing comments!
        let handEditedYAML = yamlStr + "\nmaxHistoryRecords: 35 # 用户手写行尾注释\n"
        try handEditedYAML.write(to: tmpCfg, atomically: true, encoding: .utf8)

        let reloaded = AppPreferences(customConfigURL: tmpCfg)
        expect(reloaded.config.borderWidth == 6, "Reloaded YAML borderWidth matches")
        expect(reloaded.config.themeColorHex == "#18A0FB", "Reloaded YAML preserves # inside quoted hex color")
        expect(reloaded.config.snipHotkey.yamlString == "Ctrl+Cmd+A", "Reloaded YAML human-readable hotkey matches")
        expect(reloaded.config.logLevel == .debug, "Reloaded YAML enum logLevel matches")
        expect(reloaded.config.maxHistoryRecords == 35, "Reloaded YAML strips trailing inline comment cleanly")
        expect(reloaded.config.mouseQuickThumbnailPin.mod == .shift && reloaded.config.mouseQuickThumbnailPin.trigger == .leftDoubleClick, "Reloaded YAML nested mouse binding matches")

        reloaded.resetSnipDefaults()
        expect(reloaded.config.borderWidth == 2, "Restore defaults resets borderWidth to 2")

        var comps = DateComponents()
        comps.year = 2026; comps.month = 12; comps.day = 28
        comps.hour = 19; comps.minute = 25; comps.second = 8
        let fixedDate = Calendar(identifier: .gregorian).date(from: comps)!
        let expanded = OutputNaming.expandPattern("Gecko_$yyyy-MM-dd_HH-mm-ss$.png", date: fixedDate)
        expect(expanded == "Gecko_2026-12-28_19-25-08.png", "Snipaste date token expansion")
        print("✅ [PASS] 3/7 带详细字段与枚举注释的 YAML 配置文件读写、手写注释解析与命名模板测试")
    }

    // 4. Annotation History (Undo/Redo/Eraser/Counter) & Retina ImageCompositor
    do {
        let history = AnnotationHistory()
        let rectItem = AnnotationItem(
            tool: .rectangle,
            style: AnnotationStyle(colorHex: "#EF4444", lineWidth: 3),
            startPoint: CGPoint(x: 20, y: 20),
            endPoint: CGPoint(x: 120, y: 90)
        )
        history.append(rectItem)
        expect(rectItem.hitTest(at: CGPoint(x: 20, y: 50)), "Hollow rectangle border hit-test")
        expect(!rectItem.hitTest(at: CGPoint(x: 70, y: 55)), "Hollow rectangle interior not hit")

        let arrowItem = AnnotationItem(
            tool: .arrow,
            style: AnnotationStyle(colorHex: "#18A0FB", lineWidth: 4),
            startPoint: CGPoint(x: 10, y: 10),
            endPoint: CGPoint(x: 160, y: 100)
        )
        history.append(arrowItem)

        let mosaicItem = AnnotationItem(
            tool: .mosaic,
            style: AnnotationStyle(mosaicEffect: .pixelate, mosaicAreaMode: .rectangle),
            startPoint: CGPoint(x: 30, y: 30),
            endPoint: CGPoint(x: 100, y: 80)
        )
        history.append(mosaicItem)
        expect(history.items.count == 3, "3 items recorded")

        // Simulate Eraser removing arrowItem
        history.removeItem(id: arrowItem.id)
        expect(history.items.count == 2, "Eraser removed item")
        expect(history.undo(), "Undo restores erased item")
        expect(history.items.count == 3, "3 items after undo")
        expect(history.redo(), "Redo re-applies erase")
        expect(history.items.count == 2, "2 items after redo")

        let base = makeTestImage(width: 400, height: 240, text: nil)

        // Verify path-based partial erasing (Snipaste behavior: erases only pixels along brush path, leaving rest intact!)
        let eraseHistory = AnnotationHistory()
        let solidRed = AnnotationItem(
            tool: .pencil,
            style: AnnotationStyle(colorHex: "#FF0000", lineWidth: 26),
            startPoint: CGPoint(x: 100, y: 20),
            endPoint: CGPoint(x: 100, y: 100),
            points: [CGPoint(x: 100, y: 20), CGPoint(x: 100, y: 100)]
        )
        eraseHistory.append(solidRed)
        let horizontalEraser = AnnotationItem(
            tool: .eraser,
            style: AnnotationStyle(lineWidth: 5), // eraser width = 20pt
            startPoint: CGPoint(x: 40, y: 60),
            endPoint: CGPoint(x: 160, y: 60),
            points: [CGPoint(x: 40, y: 60), CGPoint(x: 160, y: 60)]
        )
        eraseHistory.append(horizontalEraser)

        let erasedComposite = ImageCompositor.renderComposite(
            baseCGImage: base,
            logicalSize: NSSize(width: 200, height: 120),
            annotations: eraseHistory.items
        )
        let pxBuf = NormalizedPixelBuffer(cgImage: erasedComposite)
        // Logical (100, 60) -> physical (200, 120) was hit by horizontal eraser -> must be restored to pure white!
        let centerErasedPx = pxBuf.pixelAt(x: 200, y: 120)
        expect(centerErasedPx.r > 250 && centerErasedPx.g > 250 && centerErasedPx.b > 250, "Pixels along eraser path restored to original white background")
        // Logical (100, 92) -> physical (200, 56 from top) is untouched upper part of red stroke -> must still be RED!
        let upperRemainingPx = pxBuf.pixelAt(x: 200, y: 56)
        expect(upperRemainingPx.r > 220 && upperRemainingPx.g < 40 && upperRemainingPx.b < 40, "Untouched portion of stroke remains vivid red")

        let out = ImageCompositor.renderComposite(
            baseCGImage: base,
            logicalSize: NSSize(width: 200, height: 120),
            annotations: history.items
        )
        expect(out.width == 400 && out.height == 240, "Composite preserves full Retina pixel dimensions")
        print("✅ [PASS] 4/6 标注图元、路径级局部橡皮擦、Undo/Redo 栈与 CoreImage 马赛克合成测试")
    }

    // 5. Text-to-Image & Color-Card Pin Conversion
    do {
        let tmpCfg = FileManager.default.temporaryDirectory.appendingPathComponent("gecko_t5_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmpCfg) }
        let prefs = AppPreferences(customConfigURL: tmpCfg)

        let textPin = TextToImageRenderer.render(text: "Gecko 贴图文字转换\nAaOo012", prefs: prefs, scaleFactor: 2.0)
        expect(textPin != nil && (textPin?.cgImage.width ?? 0) > 100, "Text converted to Retina CGImage pin")

        let colorPin = TextToImageRenderer.render(text: "#18A0FB", prefs: prefs, scaleFactor: 2.0)
        expect(colorPin?.logicalSize.width == 156, "HEX color string rendered as color swatch card")

        prefs.config.doNotConvertFilePathsToPin = true
        expect(TextToImageRenderer.render(text: "/bin/ls", prefs: prefs) == nil, "Existing file path skipped when configured")
        print("✅ [PASS] 5/6 文字/颜色转贴图卡片与文件路径过滤测试")
    }

    // 6. Dual-Engine OCR: Vision Script CLI + In-Process Vision + OpenAI Compatible Protocol
    do {
        expect(
            OCRService.normalizeChatCompletionsURL("https://api.openai.com")?.absoluteString == "https://api.openai.com/v1/chat/completions",
            "Root domain normalized to /v1/chat/completions"
        )
        expect(
            OCRService.normalizeChatCompletionsURL("https://qianfan.baidubce.com/v2/")?.absoluteString == "https://qianfan.baidubce.com/v2/chat/completions",
            "Custom versioned path normalized to /chat/completions"
        )

        let ocrImage = makeTestImage(width: 560, height: 150, text: "Gecko Vision 2026")

        // Verify OpenAI multimodal payload builder & parser
        let llmCfg = OpenAICompatibleOCRConfig(
            baseURL: "https://api.openai.com/v1",
            apiKey: "sk-test-token",
            model: "gpt-4o-mini",
            prompt: "识别文字"
        )
        let urlReq = try OCRService.buildOpenAIRequest(cgImage: ocrImage, config: llmCfg, stream: true, disableReasoning: true)
        expect(urlReq.value(forHTTPHeaderField: "Authorization") == "Bearer sk-test-token", "Bearer header set")
        let bodyText = String(data: urlReq.httpBody ?? Data(), encoding: .utf8) ?? ""
        expect(
            bodyText.contains("data:image/png;base64,") &&
            bodyText.contains("gpt-4o-mini") &&
            bodyText.contains("\"stream\":true") &&
            bodyText.contains("\"reasoning_effort\":\"none\""),
            "Multimodal base64 image_url payload with SSE stream & reasoning_effort=none"
        )

        // Verify local/LAN no-API-key support & proxy bypass detection + SSE delta parser + oversized image downscaling
        expect(AppPreferences.isLocalOrLANEndpoint("http://localhost:11434/v1"), "localhost detected as local endpoint")
        expect(AppPreferences.isLocalOrLANEndpoint("http://192.168.1.50:8000/v1"), "LAN IP detected as local endpoint")
        expect(!AppPreferences.isLocalOrLANEndpoint("https://api.openai.com/v1"), "Cloud domain not treated as local endpoint")

        let localTransCfg = OpenAICompatibleTranslationConfig(
            baseURL: "http://localhost:11434/v1",
            apiKey: "",
            model: "gemma4:12b",
            promptTemplate: "Translate to {target_language}"
        )
        expect(localTransCfg.isConfigured, "Local Ollama endpoint works without dummy API key")

        let sseDelta = OCRService.parseOpenAISSELine(#"data: {"choices":[{"delta":{"reasoning":"thinking...","content":"你好 Gecko"}}]}"#)
        expect(sseDelta.contentDelta == "你好 Gecko" && !sseDelta.isDone && sseDelta.errorMessage == nil, "SSE delta content extracted cleanly")
        let sseDone = OCRService.parseOpenAISSELine("data: [DONE]")
        expect(sseDone.isDone && sseDone.contentDelta == nil, "SSE [DONE] sentinel parsed")

        let hugeImage = makeTestImage(width: 3200, height: 1200, text: "5K Retina Downscale")
        if let scaledVision = OCRService.prepareVisionImage(hugeImage, maxDimension: 2048) {
            expect(scaledVision.mimeType == "image/jpeg" && scaledVision.data.count < 500_000, "Oversized >2048px screenshot downscaled & JPEG compressed")
        } else {
            expect(false, "prepareVisionImage failed on oversized image")
        }

        let mockResp = #"{"choices":[{"message":{"role":"assistant","content":"```\nGecko Vision 2026\n```"}}]}"#.data(using: .utf8)!
        let parsedMock = try OCRService.parseOpenAIChatResponse(mockResp)
        expect(parsedMock == "Gecko Vision 2026", "OpenAI response parsed & fence stripped")

        // Verify in-process Apple Vision OCR
        let inProcRes = try await OCRService.recognizeWithVision(cgImage: ocrImage, languages: ["en-US", "zh-Hans"])
        expect(inProcRes.text.contains("Gecko") && inProcRes.text.contains("2026"), "In-process Vision recognized 'Gecko Vision 2026'")

        // Verify compiled `scripts/vision_ocr.swift` CLI binary end-to-end!
        if let visionBin = ProcessInfo.processInfo.environment["GECKO_VISION_BIN"] {
            let tmpPNG = FileManager.default.temporaryDirectory.appendingPathComponent("gecko_ocr_cli_\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: tmpPNG) }
            try OCRService.encodePNG(ocrImage)?.write(to: tmpPNG)

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: visionBin)
            proc.arguments = [tmpPNG.path, "--langs", "en-US,zh-Hans"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let cliOut = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            expect(proc.terminationStatus == 0 && cliOut.contains("Gecko") && cliOut.contains("2026"), "vision_ocr.swift CLI recognized text: \(cliOut)")
        }
        print("✅ [PASS] 6/6 系统 Vision (Swift 脚本 + 原生) 与 OpenAI 兼容大模型协议测试")
    }

    // 7. Tilde Path Abbreviation & MP4 / Animated GIF Exporter Pipeline
    do {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        expect(PathFormatter.abbreviateWithTilde(home + "/.gecko/config.json") == "~/.gecko/config.json", "Home directory abbreviated to ~")
        expect(PathFormatter.expandTilde("~/.gecko/config.json") == home + "/.gecko/config.json", "~ expands back to full home path")

        // Generate a synthetic 12-frame 240x160 MP4 clip via AVAssetWriter
        let srcMP4 = FileManager.default.temporaryDirectory.appendingPathComponent("gecko_vid_src_\(UUID().uuidString).mp4")
        let outMP4 = FileManager.default.temporaryDirectory.appendingPathComponent("gecko_vid_out_\(UUID().uuidString).mp4")
        let outGIF = FileManager.default.temporaryDirectory.appendingPathComponent("gecko_vid_out_\(UUID().uuidString).gif")
        defer {
            try? FileManager.default.removeItem(at: srcMP4)
            try? FileManager.default.removeItem(at: outMP4)
            try? FileManager.default.removeItem(at: outGIF)
        }

        let writer = try AVAssetWriter(outputURL: srcMP4, fileType: .mp4)
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 240,
            AVVideoHeightKey: 160
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: 240,
                kCVPixelBufferHeightKey as String: 160
            ]
        )
        writer.add(vInput)
        expect(writer.startWriting(), "Synthetic MP4 writer starts")
        writer.startSession(atSourceTime: .zero)

        for frameIdx in 0..<12 {
            var pbOut: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, 240, 160, kCVPixelFormatType_32BGRA, nil, &pbOut)
            if let pb = pbOut {
                CVPixelBufferLockBaseAddress(pb, [])
                if let ptr = CVPixelBufferGetBaseAddress(pb) {
                    memset(ptr, Int32(40 + frameIdx * 15), CVPixelBufferGetDataSize(pb))
                }
                CVPixelBufferUnlockBaseAddress(pb, [])
                while !vInput.isReadyForMoreMediaData {
                    try await Task.sleep(nanoseconds: 5_000_000)
                }
                let pts = CMTime(value: CMTimeValue(frameIdx), timescale: 12)
                expect(adaptor.append(pb, withPresentationTime: pts), "Append synthetic video frame \(frameIdx)")
            }
        }
        vInput.markAsFinished()
        await writer.finishWriting()
        expect(writer.status == .completed, "Synthetic MP4 finalized")

        let meta = try await RecordingExporter.inspectVideo(at: srcMP4)
        expect(meta.pixelSize.width == 240 && meta.pixelSize.height == 160, "MP4 metadata pixel dimensions match")

        // Test MP4 export
        try await RecordingExporter.exportMP4(
            sourceURL: srcMP4,
            totalDuration: meta.durationSeconds,
            trimStart: 0.0,
            trimEnd: meta.durationSeconds,
            destinationURL: outMP4
        )
        expect(FileManager.default.fileExists(atPath: outMP4.path), "MP4 exported cleanly")

        // Test Animated GIF export at 50% scale (120x80) with bottom progress bar!
        try await RecordingExporter.exportGIF(
            sourceURL: srcMP4,
            totalDuration: meta.durationSeconds,
            trimStart: 0.0,
            trimEnd: meta.durationSeconds,
            fps: 10,
            scalePercent: 50,
            showProgressBar: true,
            destinationURL: outGIF
        )
        let gifData = try Data(contentsOf: outGIF)
        let gifHeader = String(data: gifData.prefix(6), encoding: .ascii) ?? ""
        expect(gifHeader == "GIF89a" || gifHeader == "GIF87a", "Animated GIF has valid GIF87a/GIF89a header (\(gifHeader))")
        if let gifSrc = CGImageSourceCreateWithData(gifData as CFData, nil),
           let firstFrame = CGImageSourceCreateImageAtIndex(gifSrc, 0, nil) {
            expect(CGImageSourceGetCount(gifSrc) >= 5, "Animated GIF contains multiple frames")
            expect(firstFrame.width == 120 && firstFrame.height == 80, "50% scaled GIF dimensions are 120x80")
        } else {
            expect(false, "Failed to parse exported animated GIF")
        }

        // Test live language switching (`zh-Hans` <-> `en`) & Enhanced Tray Menu 1:1 parity
        let savedLang = AppPreferences.shared.config.displayLanguage
        let savedEnhanced = AppPreferences.shared.config.enhancedTrayMenu
        defer {
            AppPreferences.shared.config.displayLanguage = savedLang
            AppPreferences.shared.config.enhancedTrayMenu = savedEnhanced
        }

        AppPreferences.shared.config.displayLanguage = .zhHans
        AppPreferences.shared.config.enhancedTrayMenu = true
        expect(tr("截屏", "Snip") == "截屏", "Chinese runtime localization active")
        expect(PreferencesTopTab.general.localizedTitle == "常规", "Preferences general tab in Chinese")

        let appDel = AppDelegate()
        let zhMenu = NSMenu()
        appDel.rebuildTrayMenu(zhMenu)
        let zhTopTitles = zhMenu.items.prefix(7).map(\.title)
        expect(
            zhTopTitles == ["截屏", "截屏并自动复制", "自定义截屏", "贴图", "隐藏/显示所有贴图", "切换到另一贴图组", "清空截屏历史"],
            "Enhanced tray menu top 7 items match Snipaste 1:1 in Chinese (got \(zhTopTitles))"
        )

        AppPreferences.shared.config.displayLanguage = .en
        expect(tr("截屏", "Snip") == "Snip", "English runtime localization active immediately")
        expect(PreferencesTopTab.general.localizedTitle == "General", "Preferences general tab switches live to English")
        expect(GeckoLogLevel.debug.displayName == "Debug", "Log level display name switches live to English")

        let enMenu = NSMenu()
        appDel.rebuildTrayMenu(enMenu)
        let enTopTitles = enMenu.items.prefix(7).map(\.title)
        expect(
            enTopTitles == ["Snip", "Snip and copy", "Custom snip", "Paste", "Hide/Show all images", "Switch to another image group", "Clear snip history"],
            "Enhanced tray menu top 7 items switch live to English (got \(enTopTitles))"
        )

        // Test AppRelocator Applications folder detection
        expect(
            AppRelocator.isInApplicationsFolder(URL(fileURLWithPath: "/Applications/Gecko.app")),
            "/Applications/Gecko.app recognized as inside Applications"
        )
        expect(
            !AppRelocator.isInApplicationsFolder(URL(fileURLWithPath: "/Users/test/Downloads/Gecko.app")),
            "~/Downloads/Gecko.app recognized as outside Applications (needs auto-move)"
        )

        // Test embedded non-jumping toolbar Row 1 topY & maxX invariance across 1, 2, and 3 rows
        // (Row 1 only -> Row 1 + Video Bar -> Row 1 + Shape Style Bar + Video Bar!)
        let tbVM = SnipToolbarViewModel()
        let tbWin = SnipToolbarWindow(viewModel: tbVM)
        let mockScreen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let mockSel = NSRect(x: 300, y: 300, width: 600, height: 350)

        tbWin.reposition(near: mockSel, on: mockScreen)
        let frame1Row = tbWin.frame

        tbVM.isRecordingBarVisible = true
        tbWin.reposition(near: mockSel, on: mockScreen)
        let frame2RowVideo = tbWin.frame

        tbVM.selectSlot(.shapes) // Rectangle tool active simultaneously with Video Recording Bar!
        tbWin.reposition(near: mockSel, on: mockScreen)
        let frame3RowBoth = tbWin.frame

        expect(tbVM.activeTool == .rectangle && tbVM.isRecordingBarVisible, "Rectangle tool and Video Bar coexist simultaneously")
        expect(
            abs(frame1Row.maxY - frame2RowVideo.maxY) < 0.5 && abs(frame1Row.maxY - frame3RowBoth.maxY) < 0.5,
            "Primary screenshot toolbar topY stays 100% motionless across 1/2/3 rows (\(frame1Row.maxY) vs \(frame2RowVideo.maxY) vs \(frame3RowBoth.maxY))"
        )
        expect(
            abs(frame1Row.maxX - frame2RowVideo.maxX) < 0.5 && abs(frame1Row.maxX - frame3RowBoth.maxX) < 0.5,
            "Primary screenshot toolbar maxX stays 100% motionless across 1/2/3 rows"
        )
        expect(
            frame3RowBoth.height > frame2RowVideo.height && frame2RowVideo.height > frame1Row.height,
            "Sub-bars expand downward cleanly (\(frame1Row.height) -> \(frame2RowVideo.height) -> \(frame3RowBoth.height))"
        )
        tbWin.close()

        print("✅ [PASS] 7/8 家目录 ~ 路径、增强版托盘菜单、中英文实时切换、不跳页内嵌录屏栏及 MP4 / GIF 导出测试")
    }

    // 8. PixPin-Style Long / Scrolling Screenshot Stitcher (Vertical + Sticky Header/Footer/Scrollbar + Horizontal + J/K Trim)
    do {
        // Synthesize a 640px-tall virtual document (width 240px) with distinct colored text/card bands,
        // rendered through a 220px-tall viewport that ALSO has:
        // - a stationary 24px sticky top navbar
        // - a stationary 20px sticky bottom input bar
        // - a moving 12px right-hand scrollbar!
        let W = 240
        let H = 220
        let headerH = 24
        let footerH = 20
        let bodyH = H - headerH - footerH // 176px scrollable viewport window
        let totalDocBodyH = 520

        func makeViewportFrame(scrollOffset: Int) -> CGImage {
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            let ctx = CGContext(
                data: nil,
                width: W,
                height: H,
                bitsPerComponent: 8,
                bytesPerRow: W * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            // CoreGraphics default origin is bottom-left; flip so y=0 is top!
            ctx.translateBy(x: 0, y: CGFloat(H))
            ctx.scaleBy(x: 1, y: -1)

            // Page background
            ctx.setFillColor(NSColor(srgbRed: 0.97, green: 0.98, blue: 0.99, alpha: 1.0).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

            // Draw scrolling document body inside `headerH ..< (H - footerH)`
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: headerH, width: W - 14, height: bodyH))
            for docY in stride(from: 0, to: totalDocBodyH, by: 26) {
                let viewY = headerH + (docY - scrollOffset)
                if viewY + 22 < headerH || viewY > H - footerH { continue }
                let r = CGFloat((docY * 37) % 200 + 30) / 255.0
                let g = CGFloat((docY * 73) % 190 + 40) / 255.0
                let b = CGFloat((docY * 113) % 210 + 25) / 255.0
                ctx.setFillColor(NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0).cgColor)
                let barW = 70 + ((docY * 19) % 130)
                ctx.fill(CGRect(x: 16, y: viewY + 4, width: barW, height: 14))
                ctx.setFillColor(NSColor.darkGray.cgColor)
                ctx.fill(CGRect(x: 16, y: viewY + 21, width: W - 44, height: 2))
            }
            ctx.restoreGState()

            // Stationary Sticky Top Header (`0 ..< 24`) with distinct badge texture
            ctx.setFillColor(NSColor(srgbRed: 0.12, green: 0.16, blue: 0.24, alpha: 1.0).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: W, height: headerH))
            ctx.setFillColor(NSColor.systemCyan.cgColor)
            ctx.fill(CGRect(x: 14, y: 6, width: 58, height: 12))

            // Stationary Sticky Bottom Footer (`H - 20 ..< H`) with distinct input-box border
            ctx.setFillColor(NSColor(srgbRed: 0.18, green: 0.20, blue: 0.25, alpha: 1.0).cgColor)
            ctx.fill(CGRect(x: 0, y: H - footerH, width: W, height: footerH))
            ctx.setFillColor(NSColor.systemOrange.cgColor)
            ctx.fill(CGRect(x: 18, y: H - footerH + 5, width: 92, height: 10))

            // Moving right-hand scrollbar thumb (moves opposite to content!)
            let thumbY = headerH + Int(Double(scrollOffset) / Double(max(1, totalDocBodyH - bodyH)) * Double(bodyH - 36))
            ctx.setFillColor(NSColor.gray.cgColor)
            ctx.fill(CGRect(x: W - 8, y: thumbY, width: 5, height: 34))

            return ctx.makeImage()!
        }

        let vStitcher = ScrollingStitcher(direction: .vertical)
        let offsets = [0, 48, 102, 160, 215, 275, 330]
        let initOut = vStitcher.appendFrame(makeViewportFrame(scrollOffset: offsets[0]))
        expect(initOut == .initialized(width: W, height: H), "Vertical stitcher initialized (\(initOut))")

        // Feed duplicate stationary frame -> unchanged
        expect(vStitcher.appendFrame(makeViewportFrame(scrollOffset: 0)) == .unchanged, "Stationary scroll frame ignored")

        for off in offsets.dropFirst() {
            let res = vStitcher.appendFrame(makeViewportFrame(scrollOffset: off))
            if case .appended(let added, _) = res {
                expect(added > 40 && added < 70, "Vertical frame scroll delta detected accurately (\(added)px)")
            } else {
                expect(false, "Expected .appended at offset \(off), got \(res)")
            }
        }

        // Feed backward scroll (330 -> 280) and intermediate re-scroll (310) -> both ignored without duplicating!
        let lenBeforeBack = vStitcher.totalStitchedLength
        let backOutcome = vStitcher.appendFrame(makeViewportFrame(scrollOffset: 280))
        expect(backOutcome == .scrolledBackward, "Backward scroll detected and ignored (\(backOutcome))")
        expect(vStitcher.appendFrame(makeViewportFrame(scrollOffset: 310)) == .scrolledBackward, "Re-scroll still above high-water mark ignored")
        expect(vStitcher.totalStitchedLength == lenBeforeBack, "Backward scroll did not add duplicate height")

        // Resume scrolling past high-water mark (330 -> 370 = +40px) -> resumes stitching seamlessly!
        let resumeOut = vStitcher.appendFrame(makeViewportFrame(scrollOffset: 370))
        if case .appended(let addedAfterBack, _) = resumeOut {
            expect(abs(addedAfterBack - 40) <= 2, "Resuming past high-water mark appends exact new 40px delta (got \(addedAfterBack))")
        } else {
            expect(false, "Expected seamless resume past high-water mark, got \(resumeOut)")
        }

        // Expected total stitched height = H (220) + finalOffset (370) = 590px (±3px tolerance)!
        let stitchedCG = vStitcher.renderStitchedImage()
        expect(stitchedCG != nil, "Vertical stitched CGImage rendered")
        if let cg = stitchedCG {
            expect(cg.width == W, "Vertical stitched width preserved (\(cg.width))")
            expect(abs(cg.height - (H + 370)) <= 3, "Vertical stitched height matches exact 590px with sticky header/footer deduplicated (got \(cg.height))")
        }

        // Test J/K start & end trim (`0.10 ... 0.90` = 80% of 590 = 472px)
        if let trimmedCG = vStitcher.renderStitchedImage(trimStartRatio: 0.10, trimEndRatio: 0.90) {
            expect(abs(trimmedCG.height - 472) <= 3, "Trimmed vertical long screenshot height matches 472px (got \(trimmedCG.height))")
        }

        // Test Horizontal Long Screenshot (`↔ 横向`)
        let hStitcher = ScrollingStitcher(direction: .horizontal)
        func makeHorizFrame(scrollX: Int) -> CGImage {
            let vw = 200, vh = 140
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            let ctx = CGContext(data: nil, width: vw, height: vh, bitsPerComponent: 8, bytesPerRow: vw * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: vw, height: vh))
            for colX in stride(from: 0, to: 520, by: 28) {
                let drawX = colX - scrollX
                if drawX + 20 < 0 || drawX > vw { continue }
                let c = NSColor(srgbRed: CGFloat((colX * 41) % 220) / 255.0, green: CGFloat((colX * 83) % 200) / 255.0, blue: 0.55, alpha: 1.0)
                ctx.setFillColor(c.cgColor)
                ctx.fill(CGRect(x: drawX + 3, y: 18, width: 18, height: 95))
            }
            return ctx.makeImage()!
        }

        _ = hStitcher.appendFrame(makeHorizFrame(scrollX: 0))
        _ = hStitcher.appendFrame(makeHorizFrame(scrollX: 55))
        _ = hStitcher.appendFrame(makeHorizFrame(scrollX: 115))
        if let hImg = hStitcher.renderStitchedImage() {
            expect(hImg.height == 140 && abs(hImg.width - 315) <= 3, "Horizontal stitched width matches 315x140 (got \(hImg.width)x\(hImg.height))")
        } else {
            expect(false, "Horizontal stitched CGImage failed to render")
        }

        print("✅ [PASS] 8/9 PixPin 风格纵/横向滚动长截图拼接、粘性顶底栏与滚动条去重、回滚保护及首尾裁剪测试")
    }

    // 9. Dual-Engine Translation (Apple TranslationSession Availability, Auto ZH⇄EN Detection, LLM Protocol & YAML Config)
    do {
        // Automatic direction detection: translates source into current app display language!
        let prevLang = L10n.currentLanguage
        L10n.currentLanguage = .zhHans
        expect(TranslationDirectionOption.auto.displayName == "自动检测", "Chinese display name for .auto is 自动检测")
        L10n.currentLanguage = .en
        expect(TranslationDirectionOption.auto.displayName == "Auto Detect", "English display name for .auto is Auto Detect")
        L10n.currentLanguage = prevLang

        // App in Chinese (.zhHans): English & French translate into zh-Hans; Chinese complements to en
        let pEnInZhApp = TranslationLanguageDetector.resolvePair(
            for: "Apple Translation performs fast, secure on-device language translation.",
            direction: .auto,
            appLanguage: .zhHans
        )
        expect(pEnInZhApp.sourceIdentifier == "en" && pEnInZhApp.targetIdentifier == "zh-Hans", "In zh-Hans app, English translates to zh-Hans")

        let pFrInZhApp = TranslationLanguageDetector.resolvePair(
            for: "Bonjour tout le monde, comment allez-vous aujourd'hui ?",
            direction: .auto,
            appLanguage: .zhHans
        )
        expect(pFrInZhApp.sourceIdentifier == "fr" && pFrInZhApp.targetIdentifier == "zh-Hans", "In zh-Hans app, French translates to zh-Hans")

        // App in English (.en): Chinese & French translate into en!
        let pZh = TranslationLanguageDetector.resolvePair(
            for: "优先使用 Swift Translation 框架（TranslationSession）进行本地离线翻译",
            direction: .auto,
            appLanguage: .en
        )
        expect(pZh.sourceIdentifier.hasPrefix("zh") && pZh.targetIdentifier == "en", "In English app, Chinese translates to en")

        let pFrInEnApp = TranslationLanguageDetector.resolvePair(
            for: "Bonjour tout le monde, comment allez-vous aujourd'hui ?",
            direction: .auto,
            appLanguage: .en
        )
        expect(pFrInEnApp.sourceIdentifier == "fr" && pFrInEnApp.targetIdentifier == "en", "In English app, French translates to en (current app display language!)")

        // Manual override
        let pForced = TranslationLanguageDetector.resolvePair(for: "Hello", direction: .zhToEn)
        expect(pForced.sourceIdentifier == "zh-Hans" && pForced.targetIdentifier == "en", "Manual zhToEn override respected")

        // Live macOS Translation framework LanguageAvailability query
        let availState = await TranslationService.checkAppleAvailability(for: pZh)
        expect(
            availState == .installed || availState == .needsDownload,
            "macOS Translation framework supports zh-Hans -> en (\(availState))"
        )

        // OpenAI-compatible LLM Translation request builder
        let llmCfg = OpenAICompatibleTranslationConfig(
            baseURL: "https://api.example.com/v1/",
            apiKey: "sk-trans-test-123",
            model: "gpt-4o-mini",
            promptTemplate: "Translate input accurately into {target_language}."
        )
        let req = try TranslationService.buildLLMTranslationRequest(text: "你好世界", pair: pZh, config: llmCfg)
        expect(req.url?.absoluteString == "https://api.example.com/v1/chat/completions", "Translation LLM endpoint normalized")
        expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer sk-trans-test-123", "Translation LLM auth header set")
        if let bodyData = req.httpBody, let bodyStr = String(data: bodyData, encoding: .utf8) {
            expect(bodyStr.contains("Translate input accurately into English."), "Target language placeholder substituted in system prompt")
            expect(bodyStr.contains("你好世界"), "Source text included in user message")
        } else {
            expect(false, "Missing HTTP body in LLM translation request")
        }

        // YAML round-trip for Section 9 Translation settings & Feature Module Switches (LongShot / VideoRecording / OCR)
        var cfg = GeckoConfigPayload()
        cfg.enableLongScreenshot = false
        cfg.enableVideoRecording = false
        cfg.enableOCR = false
        cfg.translationPrimaryEngine = .openAICompatibleLLM
        cfg.translationDefaultDirection = .enToZh
        cfg.translationReuseOCRLLM = false
        cfg.translationLLMModel = "deepseek-chat"
        let yaml = GeckoYAMLCodec.encode(cfg)
        expect(yaml.contains("enableLongScreenshot: false") && yaml.contains("enableVideoRecording: false") && yaml.contains("enableOCR: false"), "YAML encodes feature toggle switches")
        expect(yaml.contains("translationPrimaryEngine: \"llm\""), "YAML encodes translationPrimaryEngine")
        expect(yaml.contains("#   - \"apple\""), "YAML documents translationPrimaryEngine enum options")
        let decoded = GeckoYAMLCodec.decode(yaml)
        expect(
            decoded?.enableLongScreenshot == false &&
            decoded?.enableVideoRecording == false &&
            decoded?.enableOCR == false &&
            decoded?.translationPrimaryEngine == .openAICompatibleLLM &&
            decoded?.translationDefaultDirection == .enToZh &&
            decoded?.translationReuseOCRLLM == false &&
            decoded?.translationLLMModel == "deepseek-chat",
            "YAML decodes feature module switches & Section 9 translation settings losslessly"
        )

        // Verify per-tool independent stroke widths (2px / 4px / 8px) & Snipaste `Tab` paired sub-tool toggling + YAML custom tool hotkeys
        let styleVM = SnipToolbarViewModel()
        styleVM.selectSubTool(.rectangle)
        styleVM.style.lineWidth = 2.0
        styleVM.selectSubTool(.arrow)
        styleVM.style.lineWidth = 4.0
        styleVM.selectSubTool(.mosaic)
        styleVM.style.lineWidth = 8.0

        styleVM.selectSubTool(.rectangle)
        expect(styleVM.style.lineWidth == 2.0, "Rectangle retains independent 2px stroke width (got \(styleVM.style.lineWidth))")
        expect(styleVM.togglePairedSubTool() && styleVM.activeTool == .ellipse, "Tab toggles Rectangle -> Ellipse")
        styleVM.selectSubTool(.arrow)
        expect(styleVM.style.lineWidth == 4.0, "Arrow retains independent 4px stroke width (got \(styleVM.style.lineWidth))")
        expect(styleVM.togglePairedSubTool() && styleVM.activeTool == .line, "Tab toggles Arrow -> Line")
        styleVM.selectSubTool(.mosaic)
        expect(styleVM.style.lineWidth == 8.0 && styleVM.style.mosaicEffect == .pixelate, "Mosaic retains independent 8px stroke width")
        expect(styleVM.togglePairedSubTool() && styleVM.style.mosaicEffect == .gaussianBlur, "Tab toggles Mosaic -> Gaussian Blur")

        var hkPayload = GeckoConfigPayload()
        expect(!hkPayload.toolRectangleHotkey.isEnabled && !hkPayload.toolMarkerHotkey.isEnabled, "Snipaste factory default leaves tool hotkeys unbound")
        hkPayload.toolRectangleHotkey = HotkeyBinding.fromYAMLString("R") ?? .unbound
        let hkDecoded = GeckoYAMLCodec.decode(GeckoYAMLCodec.encode(hkPayload))
        expect(hkDecoded?.toolRectangleHotkey.displayString == "R", "Custom single-key tool shortcut round-trips through YAML")

        // Verify toolbar dynamically hides LongShot, Video Recording, and OCR buttons when disabled in Preferences
        let savedLS = AppPreferences.shared.config.enableLongScreenshot
        let savedVR = AppPreferences.shared.config.enableVideoRecording
        let savedOCR = AppPreferences.shared.config.enableOCR
        defer {
            AppPreferences.shared.config.enableLongScreenshot = savedLS
            AppPreferences.shared.config.enableVideoRecording = savedVR
            AppPreferences.shared.config.enableOCR = savedOCR
        }
        AppPreferences.shared.config.enableLongScreenshot = true
        AppPreferences.shared.config.enableVideoRecording = true
        AppPreferences.shared.config.enableOCR = true
        let toggleVM = SnipToolbarViewModel()
        let toggleWin = SnipToolbarWindow(viewModel: toggleVM)
        toggleWin.reposition(near: NSRect(x: 200, y: 200, width: 500, height: 300), on: NSRect(x: 0, y: 0, width: 1440, height: 900))
        let fullToolbarWidth = toggleWin.frame.width

        AppPreferences.shared.config.enableLongScreenshot = false
        AppPreferences.shared.config.enableVideoRecording = false
        AppPreferences.shared.config.enableOCR = false
        toggleWin.reposition(near: NSRect(x: 200, y: 200, width: 500, height: 300), on: NSRect(x: 0, y: 0, width: 1440, height: 900))
        let minimalToolbarWidth = toggleWin.frame.width
        expect(minimalToolbarWidth < fullToolbarWidth - 60, "Disabling LongShot, Video Recording & OCR hides all 3 buttons from toolbar (\(fullToolbarWidth) -> \(minimalToolbarWidth))")
        toggleWin.close()

        // Verify standard Edit menu installs ⌘A (selectAll:), ⌘C, ⌘V, ⌘X, ⌘Z for all TextFields & TextEditors
        let menuAppDel = AppDelegate()
        menuAppDel.setupStandardMainMenu()
        let editSubmenu = NSApp.mainMenu?.items.dropFirst().first?.submenu
        let hasSelectAll = editSubmenu?.items.contains(where: { $0.keyEquivalent == "a" && $0.action == #selector(NSText.selectAll(_:)) }) ?? false
        let hasPaste = editSubmenu?.items.contains(where: { $0.keyEquivalent == "v" && $0.action == #selector(NSText.paste(_:)) }) ?? false
        expect(hasSelectAll && hasPaste, "Standard Edit mainMenu provides ⌘A Select All and ⌘V Paste for TextFields & TextEditors")

        // Verify WindowDetector filters out full-screen system overlays (截屏 layer=24, 程序坞 layer=20, watermarks) & orders window hierarchy
        let dualScreens = [
            NSRect(x: 0, y: 0, width: 1512, height: 982),
            NSRect(x: -163, y: 982, width: 1920, height: 1080)
        ]
        expect(
            !WindowDetector.shouldIncludeWindow(
                ownerName: "截屏",
                title: "",
                bundleID: "com.apple.screencaptureui",
                layer: 24,
                alpha: 1.0,
                appKitRect: NSRect(x: 0, y: 0, width: 1512, height: 982),
                screenFrames: dualScreens
            ),
            "Rejects full-screen screencaptureui overlay at layer 24"
        )
        expect(
            !WindowDetector.shouldIncludeWindow(
                ownerName: "程序坞",
                title: "",
                bundleID: "com.apple.dock",
                layer: 20,
                alpha: 1.0,
                appKitRect: NSRect(x: 0, y: 0, width: 1512, height: 982),
                screenFrames: dualScreens
            ),
            "Rejects full-screen Dock container window at layer 20"
        )
        expect(
            !WindowDetector.shouldIncludeWindow(
                ownerName: "WatermarkAgent",
                title: "",
                bundleID: "com.corp.watermark",
                layer: 3,
                alpha: 0.15,
                appKitRect: NSRect(x: 0, y: 0, width: 1512, height: 982),
                screenFrames: dualScreens
            ),
            "Rejects generic layer > 0 full-screen overlay covering >= 94% of display"
        )
        expect(
            WindowDetector.shouldIncludeWindow(
                ownerName: "Window Server",
                title: "Menubar",
                bundleID: "",
                layer: 24,
                alpha: 1.0,
                appKitRect: NSRect(x: 0, y: 949, width: 1512, height: 33),
                screenFrames: dualScreens
            ),
            "Keeps thin Window Server Menubar strip"
        )
        expect(
            WindowDetector.shouldIncludeWindow(
                ownerName: "Orca",
                title: "",
                bundleID: "com.stablyai.orca",
                layer: 0,
                alpha: 1.0,
                appKitRect: NSRect(x: 53, y: 0, width: 1459, height: 949),
                screenFrames: dualScreens
            ),
            "Keeps maximized layer=0 normal app window"
        )

        let mockDetector = WindowDetector(
            candidates: [
                WindowDetector.WindowCandidate(rect: NSRect(x: 543, y: 361, width: 920, height: 436), ownerName: "访达", title: "Gecko", bundleID: "com.apple.finder", pid: 101, layer: 0),
                WindowDetector.WindowCandidate(rect: NSRect(x: 53, y: 0, width: 1459, height: 949), ownerName: "Orca", title: "", bundleID: "com.stablyai.orca", pid: 102, layer: 0)
            ],
            screenFrames: dualScreens,
            primaryHeight: 982
        )
        let hitChain = mockDetector.hierarchy(
            at: NSPoint(x: 700, y: 500),
            on: dualScreens[0],
            detectWindows: true,
            detectUIElements: false
        )
        expect(
            hitChain.count == 3 &&
            hitChain[0].label == "访达 — Gecko" &&
            hitChain[1].label == "Orca" &&
            hitChain[2].label == "全屏",
            "WindowDetector hierarchy orders front window -> enclosing background window -> full screen (got \(hitChain.map(\.label)))"
        )
        expect(GeckoConfigPayload().autoDetectUIElements == true, "Factory default enables autoDetectUIElements when Accessibility is granted")

        // Verify QR Code & Multi-QR Detection (standard poster, Wi-Fi payload, zero-margin tight crop, and dark-mode white-on-black QR)
        func generateQRCodeCGImage(_ message: String, scale: CGFloat = 7.0, quietZone: CGFloat = 24.0, invert: Bool = false) -> CGImage {
            let filter = CIFilter(name: "CIQRCodeGenerator")!
            filter.setValue(Data(message.utf8), forKey: "inputMessage")
            filter.setValue("M", forKey: "inputCorrectionLevel")
            var ci = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            if quietZone == 0 {
                // CIQRCodeGenerator includes a 1-module quiet border (~scale px); crop right into the black finder modules!
                let insetRect = ci.extent.insetBy(dx: scale, dy: scale)
                ci = ci.cropped(to: insetRect)
            }
            if invert, let inv = CIFilter(name: "CIColorInvert") {
                inv.setValue(ci, forKey: kCIInputImageKey)
                ci = inv.outputImage!
            }
            let rawCG = CIContext(options: nil).createCGImage(ci, from: ci.extent)!
            guard quietZone > 0 else { return rawCG }

            let w = rawCG.width + Int(quietZone * 2)
            let h = rawCG.height + Int(quietZone * 2)
            let ctx = CGContext(
                data: nil,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            ctx.setFillColor((invert ? NSColor.black : NSColor.white).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.interpolationQuality = .none
            ctx.draw(rawCG, in: CGRect(x: Int(quietZone), y: Int(quietZone), width: rawCG.width, height: rawCG.height))
            return ctx.makeImage()!
        }

        // 1. Multi-QR side-by-side image (URL QR on left + Wi-Fi QR on right)
        let qrLeft = generateQRCodeCGImage("https://github.com/zoulux/Gecko")
        let qrRight = generateQRCodeCGImage("WIFI:T:WPA;S:GeckoOffice;P:SuperSecret88;;")
        let multiCanvasW = qrLeft.width + qrRight.width + 60
        let multiCanvasH = max(qrLeft.height, qrRight.height) + 40
        let multiCtx = CGContext(
            data: nil,
            width: multiCanvasW,
            height: multiCanvasH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        multiCtx.setFillColor(NSColor.white.cgColor)
        multiCtx.fill(CGRect(x: 0, y: 0, width: multiCanvasW, height: multiCanvasH))
        multiCtx.interpolationQuality = .none
        multiCtx.draw(qrLeft, in: CGRect(x: 16, y: 20, width: qrLeft.width, height: qrLeft.height))
        multiCtx.draw(qrRight, in: CGRect(x: qrLeft.width + 36, y: 20, width: qrRight.width, height: qrRight.height))
        let multiQRImage = multiCtx.makeImage()!

        let multiHits = OCRService.detectBarcodesSync(in: multiQRImage)
        expect(multiHits.count == 2, "Detects both QR codes in multi-QR screenshot (got \(multiHits.count))")
        expect(
            multiHits.first?.payload == "https://github.com/zoulux/Gecko" &&
            multiHits.first?.openableURL?.absoluteString == "https://github.com/zoulux/Gecko",
            "Left QR code decoded with openable browser URL"
        )
        expect(
            multiHits.last?.wifiInfo?.ssid == "GeckoOffice" &&
            multiHits.last?.wifiInfo?.password == "SuperSecret88",
            "Right Wi-Fi QR code decoded with SSID & password extraction"
        )

        // 2. Zero-margin tightly cropped QR code (0px white border)
        let tightCroppedQR = generateQRCodeCGImage("www.example.com/qr-tight", scale: 5.0, quietZone: 0)
        let tightHits = OCRService.detectBarcodesSync(in: tightCroppedQR)
        expect(
            tightHits.first?.payload == "www.example.com/qr-tight" &&
            tightHits.first?.openableURL?.absoluteString == "https://www.example.com/qr-tight",
            "Zero-margin tightly-cropped QR code recovered and bare www. link normalized to https://"
        )

        // 3. Dark-mode inverted QR code (white modules on black background)
        let darkModeQR = generateQRCodeCGImage("https://github.com/zoulux/homebrew-gecko", scale: 6.0, quietZone: 12.0, invert: true)
        let darkHits = OCRService.detectBarcodesSync(in: darkModeQR)
        expect(
            darkHits.first?.payload == "https://github.com/zoulux/homebrew-gecko",
            "Dark-mode white-on-black QR code decoded via inversion fallback"
        )

        // 4. Verify `hidePinsDuringSnip` defaults to false, YAML round-trips, PinPanel stays visible & detectable by default, and hides/restores when enabled
        expect(GeckoConfigPayload().hidePinsDuringSnip == false, "hidePinsDuringSnip defaults to false (keep pins visible while snipping)")
        var pinHideCfg = GeckoConfigPayload()
        pinHideCfg.hidePinsDuringSnip = true
        let pinHideYAML = GeckoYAMLCodec.encode(pinHideCfg)
        expect(
            pinHideYAML.contains("hidePinsDuringSnip: true") &&
            GeckoYAMLCodec.decode(pinHideYAML)?.hidePinsDuringSnip == true,
            "hidePinsDuringSnip round-trips through annotated YAML"
        )

        let savedAutoBackup = AppPreferences.shared.config.autoBackup
        AppPreferences.shared.config.autoBackup = false
        defer { AppPreferences.shared.config.autoBackup = savedAutoBackup }

        let testPinImg = makeTestImage(width: 240, height: 160, text: "Pin")
        let testPinRect = NSRect(x: 220, y: 260, width: 120, height: 80)
        let testPin = PinManager.shared.pinImage(testPinImg, at: testPinRect, skipFlash: true)
        defer { PinManager.shared.closePanel(testPin, permanentDestroy: true) }

        expect(testPin.hidesOnDeactivate == false, "PinPanel never auto-hides on app deactivation")
        let pinWinIDs = PinManager.shared.visibleCurrentGroupPinWindowIDs
        expect(testPin.windowNumber > 0 && pinWinIDs.contains(CGWindowID(testPin.windowNumber)), "Visible PinPanel windowID exposed for ScreenSnapshotService & WindowDetector inclusion")

        PinManager.shared.setTemporarilyHiddenForSnip(true)
        expect(
            !testPin.isVisible &&
            PinManager.shared.visibleCurrentGroupPinWindowIDs.isEmpty &&
            PinManager.shared.arePinsHidden == false,
            "setTemporarilyHiddenForSnip(true) hides PinPanel without mutating manual arePinsHidden state"
        )
        PinManager.shared.setTemporarilyHiddenForSnip(false)
        expect(
            testPin.isVisible &&
            PinManager.shared.visibleCurrentGroupPinWindowIDs.contains(CGWindowID(testPin.windowNumber)),
            "setTemporarilyHiddenForSnip(false) restores PinPanel after snip finishes"
        )

        // 5. Verify 16KB sliding-tile NormalizedPixelBuffer (zero full-screen RGBA allocation & exact 4-quadrant orientation)
        let quadW = 320, quadH = 240
        let quadCtx = CGContext(
            data: nil,
            width: quadW,
            height: quadH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        // Note: CGContext user-space origin is bottom-left!
        // Top-left in image (y=0..120) -> user-space y=120..240, x=0..160 (Red)
        quadCtx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        quadCtx.fill(CGRect(x: 0, y: 120, width: 160, height: 120))
        // Top-right in image (y=0..120, x=160..320) -> user-space y=120..240, x=160..320 (Green)
        quadCtx.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
        quadCtx.fill(CGRect(x: 160, y: 120, width: 160, height: 120))
        // Bottom-left in image (y=120..240, x=0..160) -> user-space y=0..120, x=0..160 (Blue)
        quadCtx.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        quadCtx.fill(CGRect(x: 0, y: 0, width: 160, height: 120))
        // Bottom-right in image (y=120..240, x=160..320) -> user-space y=0..120, x=160..320 (Yellow)
        quadCtx.setFillColor(red: 1, green: 1, blue: 0, alpha: 1)
        quadCtx.fill(CGRect(x: 160, y: 0, width: 160, height: 120))
        let quadCG = quadCtx.makeImage()!

        let tileBuf = NormalizedPixelBuffer(cgImage: quadCG)
        expect(tileBuf.allocatedTileByteCount == 0, "NormalizedPixelBuffer allocates 0 bytes up front")
        let tl = tileBuf.pixelAt(x: 10, y: 10)
        let trPx = tileBuf.pixelAt(x: 310, y: 10)
        let bl = tileBuf.pixelAt(x: 10, y: 230)
        let br = tileBuf.pixelAt(x: 310, y: 230)
        expect(tl.r > 245 && tl.g < 10 && tl.b < 10, "Top-left tile pixel is exact Red (got \(tl.rgbString))")
        expect(trPx.g > 245 && trPx.r < 10 && trPx.b < 10, "Top-right tile pixel is exact Green (got \(trPx.rgbString))")
        expect(bl.b > 245 && bl.r < 10 && bl.g < 10, "Bottom-left tile pixel is exact Blue (got \(bl.rgbString))")
        expect(br.r > 245 && br.g > 245 && br.b < 10, "Bottom-right edge tile pixel is exact Yellow (got \(br.rgbString))")
        expect(tileBuf.allocatedTileByteCount == 64 * 64 * 4, "NormalizedPixelBuffer reuses fixed 16KB tile instead of full-image buffer")

        // 6. Verify disk-backed SnipHistoryStore drops in-memory CGImage while preserving lossless reload & temp cleanup
        SnipHistoryStore.shared.clearAll()
        let histRec = SnipHistoryRecord(
            displayID: 1,
            screenFrame: NSRect(x: 0, y: 0, width: 320, height: 240),
            scaleFactor: 1.0,
            fullScreenCGImage: quadCG,
            selectionGlobalRect: NSRect(x: 20, y: 20, width: 100, height: 80),
            annotations: []
        )
        let spoolFileURL = histRec.imageStorage.fileURL
        SnipHistoryStore.shared.pushRecord(histRec, maxRecords: 5)
        SnipHistoryImageStorage.flushPendingWrites()
        expect(histRec.imageStorage.hasReleasedInMemoryImage, "SnipHistoryImageStorage drops in-memory CGImage once spooled to disk")
        expect(FileManager.default.fileExists(atPath: spoolFileURL.path), "History PNG exists on disk")
        let reloadedHistCG = SnipHistoryStore.shared.records.first?.loadFullScreenCGImage()
        expect(reloadedHistCG?.width == 320 && reloadedHistCG?.height == 240, "History CGImage reloads losslessly from disk on demand")

        print("✅ [PASS] 9/9 自动语种方向识别、多屏探测、一图多码二维码识别及 16KB 放大镜/磁盘历史低内存架构测试")
    }

    // -------------------------------------------------------------------------
    // 10. Brute-Force Chaos & High-Frequency Stability Test
    //     (5,000 Magnifier/Canvas CoreText frames + 120 Rapid Snip & Hotkey Storms + 80 Rapid Pin Storms + 30 Rapid OCR Cancels)
    // -------------------------------------------------------------------------
    do {
        let prefs = AppPreferences.shared
        let savedConfig = prefs.config
        defer {
            SnipSessionController.shared.endSnip()
            for p in PinManager.shared.activePins {
                PinManager.shared.closePanel(p, permanentDestroy: true)
            }
            while PinManager.shared.restoreLastClosedPin() {
                if let restored = PinManager.shared.activePins.last {
                    PinManager.shared.closePanel(restored, permanentDestroy: true)
                }
            }
            SnipHistoryStore.shared.clearAll()
            SnipHistoryImageStorage.flushPendingWrites()
            prefs.config = savedConfig
            PinManager.shared.flushBackupSynchronously()
        }

        prefs.config.autoSaveEnabled = false
        prefs.config.playSoundOnCopy = false
        prefs.config.playSoundOnQuickSave = false
        prefs.config.confirmOnEscSnip = false
        prefs.config.confirmCloseMultiplePins = false
        prefs.config.confirmDestroyMultiplePins = false

        let screenRect = NSRect(x: 0, y: 0, width: 640, height: 400)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let baseCtx = CGContext(
            data: nil,
            width: 1280,
            height: 800,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        baseCtx.setFillColor(red: 0.15, green: 0.28, blue: 0.48, alpha: 1.0)
        baseCtx.fill(CGRect(x: 0, y: 0, width: 1280, height: 800))
        baseCtx.setFillColor(red: 0.92, green: 0.36, blue: 0.22, alpha: 1.0)
        baseCtx.fill(CGRect(x: 200, y: 160, width: 600, height: 420))
        let syntheticScreenCG = baseCtx.makeImage()!

        let testSnapshot = DisplaySnapshot(
            displayID: 77,
            screenFrame: screenRect,
            scaleFactor: 2.0,
            cgImage: syntheticScreenCG,
            colorSpaceOption: .sRGB
        )
        let testDetector = WindowDetector(
            candidates: [
                .init(rect: NSRect(x: 120, y: 110, width: 180, height: 90), ownerName: "Orca", title: "Button", bundleID: "ai.stably.orca", pid: 0, layer: 0),
                .init(rect: NSRect(x: 80, y: 70, width: 420, height: 260), ownerName: "Orca", title: "Main Window — 压力测试", bundleID: "ai.stably.orca", pid: 0, layer: 0)
            ],
            screenFrames: [screenRect],
            primaryHeight: 400
        )

        // Phase A: 5,000-frame 120Hz Magnifier + SnipCanvasView.draw CoreText Stress & Font Fuzzing
        let renderCtx = CGContext(
            data: nil,
            width: 640,
            height: 400,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let fontNames = ["SF Pro", ".AppleSystemUIFont", "Menlo", "PingFang SC", "", "   ", "__NonExistentChaosFont_999__"]
        let standaloneCanvas = SnipCanvasView(snapshot: testSnapshot, prefs: prefs)

        // Pre-attach rich annotations (including multi-line CJK/Emoji text & counter badges) for canvas draw stress
        var stressStyle = AnnotationStyle()
        stressStyle.fontSize = 18
        let stressAnnotations: [AnnotationItem] = [
            AnnotationItem(tool: .rectangle, style: stressStyle, startPoint: CGPoint(x: 10, y: 10), endPoint: CGPoint(x: 120, y: 80)),
            AnnotationItem(tool: .arrow, style: stressStyle, startPoint: CGPoint(x: 20, y: 20), endPoint: CGPoint(x: 140, y: 95)),
            AnnotationItem(tool: .counter, style: stressStyle, startPoint: CGPoint(x: 60, y: 50), endPoint: CGPoint(x: 60, y: 50), counterNumber: 88),
            AnnotationItem(tool: .text, style: stressStyle, startPoint: CGPoint(x: 18, y: 110), endPoint: CGPoint(x: 18, y: 110), text: "高频放大镜压力测试 🦎\nLine 2 RGB/HEX 120Hz")
        ]

        let stressStart = DispatchTime.now()
        let sentinelCtx = NSGraphicsContext(cgContext: renderCtx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = sentinelCtx

        for frameIdx in 0..<5000 {
            prefs.config.uiFontName = fontNames[frameIdx % fontNames.count]
            prefs.config.uiFontSize = Double(11 + (frameIdx % 6))
            if frameIdx % 7 == 0 {
                prefs.config.colorFormat.toggle()
            }
            prefs.config.magnifierShowTips = (frameIdx % 3 != 0)
            prefs.config.hide1x1Hint = (frameIdx % 2 == 0)

            let cx = CGFloat((frameIdx * 19) % 720) - 40.0
            let cy = CGFloat((frameIdx * 13) % 480) - 40.0
            let sel: NSRect? = (frameIdx % 4 == 0)
                ? nil
                : NSRect(x: 60, y: 50, width: CGFloat(2 + (frameIdx % 300)), height: CGFloat(2 + (frameIdx % 220)))

            MagnifierRenderer.draw(
                in: renderCtx,
                snapshot: testSnapshot,
                cursorGlobalPoint: NSPoint(x: cx, y: cy),
                selectionGlobalRect: sel,
                prefs: prefs
            )

            if frameIdx % 25 == 0 {
                for item in stressAnnotations {
                    AnnotationRenderer.drawVectorItem(item, in: renderCtx, isSelected: frameIdx % 50 == 0)
                }
                standaloneCanvas.draw(screenRect)
            }
        }

        let currentAfter5000 = NSGraphicsContext.current
        NSGraphicsContext.restoreGraphicsState()
        let magnifierMs = (DispatchTime.now().uptimeNanoseconds - stressStart.uptimeNanoseconds) / 1_000_000
        expect(currentAfter5000 === sentinelCtx, "5,000 Magnifier & CoreText frames never corrupt NSGraphicsContext.current")
        expect(renderCtx.makeImage() != nil, "5,000 Magnifier & CoreText frames render valid bitmap in \(magnifierMs)ms")

        // Helper to synthesize key events for hotkey chaos testing
        func makeKey(_ keyCode: Int, chars: String = "", flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: 0,
                context: nil,
                characters: chars,
                charactersIgnoringModifiers: chars,
                isARepeat: false,
                keyCode: UInt16(keyCode)
            )!
        }

        // Phase B: 120-Cycle Rapid-Fire Snip Session + Full Hotkey & History Spool Storm ("频繁截图 + 各种快捷键满天飞")
        let snip = SnipSessionController.shared
        let pinMgr = PinManager.shared
        prefs.config.maxHistoryRecords = 4
        prefs.config.maxHistoryRegions = 6

        var pinnedFromSnipCount = 0
        snip.onPinRequested = { cg, rect in
            pinnedFromSnipCount += 1
            _ = pinMgr.pinImage(cg, at: rect, skipFlash: false)
        }

        for cycle in 0..<120 {
            prefs.config.completelyDisableCursor = (cycle % 3 == 0)
            prefs.config.hidePinsDuringSnip = (cycle % 4 == 0)

            let mode: SnipLaunchMode = (cycle % 9 == 0) ? .customLastRegion : .normal
            snip.startSyntheticSnipForTesting(snapshots: [testSnapshot], detector: testDetector, mode: mode)
            expect(snip.isSnipping, "Snip session \(cycle) mounted cleanly")

            // Rapid mouse moves + scroll wheel hierarchy zoom + Tab + Shift + W/A/S/D in detecting phase
            for step in 0..<6 {
                let pt = NSPoint(x: 90 + CGFloat((cycle * 11 + step * 37) % 460), y: 80 + CGFloat((cycle * 7 + step * 29) % 260))
                snip.canvasDidMoveMouse(to: pt, on: testSnapshot)
            }
            snip.canvasDidScrollWheel(deltaY: 1.5, at: NSPoint(x: 150, y: 140), on: testSnapshot)
            snip.canvasDidScrollWheel(deltaY: -1.5, at: NSPoint(x: 150, y: 140), on: testSnapshot)
            snip.canvasDidKeyDown(event: makeKey(kVK_Tab), on: testSnapshot)
            snip.canvasDidKeyDown(event: makeKey(kVK_ANSI_Grave, chars: "`"), on: testSnapshot)
            snip.canvasDidKeyDown(event: makeKey(kVK_ANSI_D, chars: "d"), on: testSnapshot)

            // Drag selection box (or lock detected window)
            let p0 = NSPoint(x: 80 + CGFloat(cycle % 60), y: 70 + CGFloat(cycle % 50))
            let p1 = NSPoint(x: p0.x + 220, y: p0.y + 150)
            snip.canvasDidMouseDown(at: p0, flags: [], clickCount: 1, on: testSnapshot)
            snip.canvasDidMouseDrag(to: p1, flags: (cycle % 5 == 0) ? [.shift] : [], on: testSnapshot)
            snip.canvasDidMouseUp(at: p1, flags: [], on: testSnapshot)

            // Barrage of annotation tool hotkeys, sub-tool Tab flips, pen width adjustments, drawing, undo/redo, Space, arrows, history replay!
            let toolBindings = [
                prefs.config.toolRectangleHotkey,
                prefs.config.toolArrowHotkey,
                prefs.config.toolPencilHotkey,
                prefs.config.toolMosaicHotkey,
                prefs.config.toolCounterHotkey,
                prefs.config.toolEraserHotkey
            ]
            let chosenBinding = toolBindings[cycle % toolBindings.count]
            var modFlags: NSEvent.ModifierFlags = []
            if (chosenBinding.carbonModifiers & UInt32(cmdKey)) != 0 { modFlags.insert(.command) }
            if (chosenBinding.carbonModifiers & UInt32(shiftKey)) != 0 { modFlags.insert(.shift) }
            if (chosenBinding.carbonModifiers & UInt32(optionKey)) != 0 { modFlags.insert(.option) }
            if (chosenBinding.carbonModifiers & UInt32(controlKey)) != 0 { modFlags.insert(.control) }
            snip.canvasDidKeyDown(event: makeKey(Int(chosenBinding.keyCode), flags: modFlags), on: testSnapshot)
            snip.canvasDidKeyDown(event: makeKey(kVK_Tab), on: testSnapshot)
            snip.canvasDidKeyDown(event: makeKey(kVK_ANSI_2, chars: "2"), on: testSnapshot)
            snip.canvasDidKeyDown(event: makeKey(kVK_ANSI_1, chars: "1"), on: testSnapshot)

            // Draw an annotation stroke inside the selection
            let drawStart = NSPoint(x: p0.x + 24, y: p0.y + 24)
            let drawMid = NSPoint(x: p0.x + 90, y: p0.y + 75)
            let drawEnd = NSPoint(x: p0.x + 150, y: p0.y + 110)
            snip.canvasDidMouseDown(at: drawStart, flags: [], clickCount: 1, on: testSnapshot)
            snip.canvasDidMouseDrag(to: drawMid, flags: [], on: testSnapshot)
            snip.canvasDidMouseDrag(to: drawEnd, flags: [], on: testSnapshot)
            snip.canvasDidMouseUp(at: drawEnd, flags: [], on: testSnapshot)

            // Inline text commit + Undo / Redo + Space toolbar hide/show + 1px arrow resize + `,` / `.` history replay
            snip.canvasDidCommitInlineText("Chaos #\(cycle) 贴图测试", at: CGPoint(x: 30, y: 80))
            snip.canvasDidKeyDown(event: makeKey(kVK_ANSI_Z, chars: "z", flags: [.command]), on: testSnapshot)
            snip.canvasDidKeyDown(event: makeKey(kVK_ANSI_Z, chars: "z", flags: [.command, .shift]), on: testSnapshot)
            snip.canvasDidKeyDown(event: makeKey(kVK_Space, chars: " "), on: testSnapshot)
            snip.canvasDidKeyDown(event: makeKey(kVK_Space, chars: " "), on: testSnapshot)
            snip.canvasDidKeyDown(event: makeKey(kVK_RightArrow, flags: [.command]), on: testSnapshot)
            snip.canvasDidKeyDown(event: makeKey(kVK_DownArrow, flags: [.shift]), on: testSnapshot)

            if cycle % 6 == 0 {
                snip.canvasDidKeyDown(event: makeKey(kVK_ANSI_Comma, chars: ","), on: testSnapshot)
                snip.canvasDidKeyDown(event: makeKey(kVK_ANSI_Period, chars: "."), on: testSnapshot)
            }

            // Terminate session via rotating real user exit paths!
            switch cycle % 5 {
            case 0:
                // F3 -> Pin to screen!
                snip.canvasDidKeyDown(event: makeKey(kVK_F3), on: testSnapshot)
            case 1:
                // Return -> Confirm / Copy!
                snip.canvasDidKeyDown(event: makeKey(kVK_Return), on: testSnapshot)
            case 2:
                // Plain `C` -> Copy pixel color & exit!
                snip.canvasDidRightMouseDown(at: drawEnd, on: testSnapshot) // clear active tool first
                snip.canvasDidKeyDown(event: makeKey(kVK_ANSI_C, chars: "c"), on: testSnapshot)
            case 3:
                // Progressive right-click backout -> cancel!
                snip.canvasDidRightMouseDown(at: drawEnd, on: testSnapshot)
                snip.canvasDidRightMouseDown(at: drawEnd, on: testSnapshot)
                snip.canvasDidRightMouseDown(at: drawEnd, on: testSnapshot)
            default:
                // Progressive Esc -> cancel!
                snip.handleProgressiveEscape()
                snip.handleProgressiveEscape()
            }

            if snip.isSnipping {
                snip.endSnip()
            }
            if cycle % 25 == 24 {
                // Periodically clear history while async disk writes are in flight to stress cancellation & orphan prevention!
                SnipHistoryStore.shared.clearAll()
            }
        }

        expect(!snip.isSnipping, "All 120 rapid snip sessions terminated cleanly without stuck state")
        expect(!pinMgr.isTemporarilyHiddenForSnip, "Floating pins are never left stuck in temporarily-hidden snip state")
        expect(pinnedFromSnipCount == 24, "All 24 F3-from-snip sessions produced floating pins (\(pinnedFromSnipCount))")

        // Verify zero orphaned PNG files in SnipHistoryImageStorage temp directory after clearing & flushing!
        SnipHistoryStore.shared.clearAll()
        SnipHistoryImageStorage.flushPendingWrites()
        let histTmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gecko_snip_history_\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        let leftoverHistoryFiles = (try? FileManager.default.contentsOfDirectory(atPath: histTmpDir.path))?.filter { $0.hasSuffix(".png") } ?? []
        expect(leftoverHistoryFiles.isEmpty, "Zero orphaned PNG files left in /tmp after 120 rapid snip & eviction cycles (found \(leftoverHistoryFiles.count))")

        // Phase C: 80-Pin Rapid Creation, Transform, CIFilter, Group Switch, Annotation & Close/Recover Storm ("频繁贴图")
        for idx in 0..<56 {
            switch idx % 4 {
            case 0:
                _ = pinMgr.pinImage(
                    syntheticScreenCG,
                    at: NSRect(x: 40 + CGFloat(idx * 4), y: 40 + CGFloat(idx * 3), width: 160, height: 110),
                    group: idx % pinMgr.totalGroups
                )
            case 1:
                _ = pinMgr.pinText("高频贴图压力测试 #\(idx)\n快捷键满天飞 · 稳定零崩溃")
            case 2:
                _ = pinMgr.pinText("#FF6B35")
            default:
                let html = NSAttributedString(string: "Rich Pin #\(idx)", attributes: [.font: NSFont.boldSystemFont(ofSize: 14)])
                _ = pinMgr.pinText("Rich Pin #\(idx)", html: html)
            }
        }
        expect(pinMgr.activePins.count >= 75, "80 total pins created rapidly across snip + text + color + image (\(pinMgr.activePins.count))")

        // Hammer pins with rapid transforms, CIFilters, offscreen CoreText HUD draws, in-pin annotations, group switches, hide/show, and close/restore!
        for (i, panel) in pinMgr.activePins.enumerated() {
            panel.applyZoom(multiplier: (i % 2 == 0) ? 1.18 : 0.86, anchorInWindow: NSPoint(x: 30, y: 30))
            panel.adjustOpacity(delta: (i % 2 == 0) ? -0.15 : 0.10)
            if i % 3 == 0 { panel.rotate90(clockwise: true) }
            if i % 4 == 0 { panel.toggleFlip(horizontal: i % 8 == 0) }
            if i % 5 == 0 { panel.isGrayscale = true }
            if i % 7 == 0 { panel.isColorInverted = true }
            if i % 9 == 0 {
                panel.toggleQuickThumbnail()
                panel.toggleQuickThumbnail()
            }
            if i % 10 == 0 {
                panel.applyRegionThumbnail(CGRect(x: 0.15, y: 0.15, width: 0.65, height: 0.65))
                panel.resetPin()
            }
            if i % 6 == 0 {
                panel.setPinAnnotationToolbarVisible(true)
                panel.contentView?.keyDown(with: makeKey(kVK_ANSI_1, chars: "1"))
                panel.setPinAnnotationToolbarVisible(false)
            }
            // Force real view drawing (including cached composited image + CoreText HUD pill!) into offscreen bitmap
            if let cv = panel.contentView {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = sentinelCtx
                cv.draw(cv.bounds)
                NSGraphicsContext.restoreGraphicsState()
            }
            _ = panel.currentCompositedCGImage()
        }

        for _ in 0..<15 {
            pinMgr.cycleNextPinGroup()
            pinMgr.toggleAllPinsVisibility()
            pinMgr.toggleAllPinsVisibility()
        }
        pinMgr.toggleGlobalClickThrough()
        pinMgr.restoreAllClickThroughPins()

        // Rapid close -> undo-close recovery -> permanent destroy storm
        let snapshotPins = Array(pinMgr.activePins.prefix(20))
        for p in snapshotPins {
            pinMgr.closePanel(p, permanentDestroy: false)
        }
        var recoveredCount = 0
        while pinMgr.restoreLastClosedPin() {
            recoveredCount += 1
        }
        expect(recoveredCount > 0 && recoveredCount <= prefs.config.recoverablePinCount, "Recoverable pin ring buffer bounded cleanly (\(recoveredCount))")

        // Flush coalesced background backup and destroy all test pins cleanly
        pinMgr.flushBackupSynchronously()
        for p in Array(pinMgr.activePins) {
            pinMgr.closePanel(p, permanentDestroy: true)
        }
        expect(pinMgr.activePins.isEmpty, "All 80 stress pins torn down cleanly with zero dangling panels")

        // Phase D: 30-Cycle Rapid OCR Re-Trigger & Cancellation Storm (`ocrRunID` isolation)
        let ocrImg = TextToImageRenderer.render(text: "Gecko Stability 104", prefs: prefs)!.cgImage
        let ocrVM = OCRResultViewModel(cgImage: ocrImg)
        for i in 0..<30 {
            ocrVM.runOCR(engine: .systemVision)
            if i % 2 == 0 {
                ocrVM.cancelRunningTask()
            }
        }
        ocrVM.runOCR(engine: .systemVision)
        var waitTicks = 0
        while ocrVM.isLoading && waitTicks < 150 {
            try await Task.sleep(nanoseconds: 20_000_000)
            waitTicks += 1
        }
        expect(!ocrVM.isLoading, "Final OCR run after 30 rapid re-trigger/cancel cycles settled cleanly")
        expect(ocrVM.recognizedText.contains("Gecko") || ocrVM.recognizedText.contains("104"), "Final OCR run preserved exact latest generation result ('\(ocrVM.recognizedText)')")

        // Phase E: Toolbar Below / Above Tight Docking & Upward Sub-Bar Unfolding Verification
        let tbVM = SnipToolbarViewModel()
        let tbWin = SnipToolbarWindow(viewModel: tbVM)
        defer {
            tbWin.contentView = nil
            tbWin.close()
        }
        let fullScreen = NSRect(x: 0, y: 0, width: 1440, height: 900)

        // 1. Normal mid-screen selection -> docks tightly below, Row 1 top (`maxY`) stays motionless on sub-bar unfold
        let midSel = NSRect(x: 300, y: 300, width: 400, height: 300)
        tbWin.reposition(near: midSel, on: fullScreen)
        let belowCollapsedFrame = tbWin.frame
        expect(!tbVM.isDockedAboveSelection, "Mid-screen selection docks toolbar below")
        expect(abs(belowCollapsedFrame.maxY - (midSel.minY - 2)) <= 1.5, "Below-docked toolbar hugs selection bottom (maxY=\(belowCollapsedFrame.maxY), expected \(midSel.minY - 2))")
        tbVM.selectSlot(.shapes)
        tbWin.reposition(near: midSel, on: fullScreen)
        let belowExpandedFrame = tbWin.frame
        expect(belowExpandedFrame.height > belowCollapsedFrame.height + 20, "Below-docked toolbar expands height for style sub-bar")
        expect(abs(belowExpandedFrame.maxY - belowCollapsedFrame.maxY) <= 1.0, "Below-docked Row 1 top stays motionless when sub-bar unfolds downward")
        tbVM.clearActiveDrawingTool()

        // 2. Bottom-of-screen narrow selection (377x377 at y=6 — exact reproduction of user screenshot!)
        let bottomNarrowSel = NSRect(x: 350, y: 6, width: 377, height: 377)
        tbWin.reposition(near: bottomNarrowSel, on: fullScreen)
        let aboveNarrowCollapsed = tbWin.frame
        expect(tbVM.isDockedAboveSelection, "Bottom-edge selection docks toolbar above")
        // Previously `minY` was `383 + 90 = 473` (huge 90pt gap!); now `383 + 28 = 411` (~4pt above the 377x377 badge!)
        expect(abs(aboveNarrowCollapsed.minY - (bottomNarrowSel.maxY + 28)) <= 1.5, "Above-docked narrow toolbar sits tightly ~4pt above W×H badge without 90pt gap (minY=\(aboveNarrowCollapsed.minY))")
        tbVM.selectSlot(.shapes)
        tbWin.reposition(near: bottomNarrowSel, on: fullScreen)
        let aboveNarrowExpanded = tbWin.frame
        expect(aboveNarrowExpanded.height > aboveNarrowCollapsed.height + 20, "Above-docked toolbar unfolds style sub-bar upward")
        expect(abs(aboveNarrowExpanded.minY - aboveNarrowCollapsed.minY) <= 1.0, "Above-docked Row 1 bottom stays 100% motionless when sub-bar unfolds upward")
        tbVM.clearActiveDrawingTool()

        // 3. Bottom-of-screen wide selection (800x377 at y=6 — zero horizontal overlap with top-left W×H badge)
        let bottomWideSel = NSRect(x: 200, y: 6, width: 800, height: 377)
        tbWin.reposition(near: bottomWideSel, on: fullScreen)
        let aboveWideCollapsed = tbWin.frame
        expect(tbVM.isDockedAboveSelection, "Bottom-edge wide selection docks toolbar above")
        expect(abs(aboveWideCollapsed.minY - bottomWideSel.maxY) <= 1.5, "Above-docked wide toolbar hugs selection top flush with W×H badge (minY=\(aboveWideCollapsed.minY))")

        print("✅ [PASS] 10/10 暴力稳定性压力测试 (5000帧 CoreText 放大镜 + 120轮高频截图/快捷键风暴 + 80张高频贴图变换 + 工具栏上下紧贴停靠测试)")
    }

    print("\n🎉 All 10 test suites (\(passedChecks) assertions) passed!")
}

let semaphore = DispatchSemaphore(value: 0)
Task { @MainActor in
    do {
        try await runAllTests()
        semaphore.signal()
    } catch {
        fputs("❌ Unhandled test error: \(error)\n", stderr)
        exit(1)
    }
}
while semaphore.wait(timeout: .now()) == .timedOut {
    RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
}
