import AppKit
import CoreGraphics
import Foundation
import XCTest
@testable import GeckoCore

final class GeckoCoreTests: XCTestCase {

    // MARK: - 1. Multi-Monitor & Retina Coordinate Mapping

    func testCoordinateRoundTripAndRetinaPixelCrop() {
        let primaryH: CGFloat = 1080
        // Secondary display above-right in CG top-left coordinates
        let cgRect = CGRect(x: 1920, y: -200, width: 640, height: 360)
        let appKitRect = CoordinateConverter.cgRectToAppKit(cgRect, primaryHeight: primaryH)
        XCTAssertEqual(appKitRect.origin.x, 1920)
        XCTAssertEqual(appKitRect.origin.y, 1080 - (-200) - 360)
        let backToCG = CoordinateConverter.appKitRectToCG(appKitRect, primaryHeight: primaryH)
        XCTAssertEqual(backToCG, cgRect)

        // Retina 2x display: logical 1440x900, physical 2880x1800
        let screenFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        // Top-left 100x50 logical selection in AppKit = (x: 0, y: 850, w: 100, h: 50)
        let topLeftSelection = NSRect(x: 0, y: 850, width: 100, height: 50)
        let crop = CoordinateConverter.pixelCropRect(
            for: topLeftSelection,
            in: screenFrame,
            imagePixelWidth: 2880,
            imagePixelHeight: 1800
        )
        XCTAssertEqual(crop, CGRect(x: 0, y: 0, width: 200, height: 100))
    }

    // MARK: - 2. Color Channel Accuracy & Magnifier HEX/RGB Formatting

    func testNormalizedPixelBufferAndColorFormatting() throws {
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
        // Fill with exact #18A0FB (24, 160, 251) in BGRA little-endian context to ensure no R/B swap!
        ctx.setFillColor(red: 24.0 / 255.0, green: 160.0 / 255.0, blue: 251.0 / 255.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let cg = try XCTUnwrap(ctx.makeImage())

        let buffer = NormalizedPixelBuffer(cgImage: cg)
        let px = buffer.pixelAt(x: 2, y: 2)
        XCTAssertEqual(Int(px.r), 24, accuracy: 1)
        XCTAssertEqual(Int(px.g), 160, accuracy: 1)
        XCTAssertEqual(Int(px.b), 251, accuracy: 1)

        let tempConfig = FileManager.default.temporaryDirectory
            .appendingPathComponent("gecko_test_cfg_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempConfig) }
        let prefs = AppPreferences(customConfigURL: tempConfig)

        let exact = PixelRGB(r: 24, g: 160, b: 251)
        prefs.config.colorFormat = .rgb
        XCTAssertEqual(prefs.formatPixelColor(exact), "24, 160, 251")

        prefs.config.colorFormat = .hex
        prefs.config.hexUppercase = false
        prefs.config.hideHexHash = false
        XCTAssertEqual(prefs.formatPixelColor(exact), "#18a0fb")

        prefs.config.hexUppercase = true
        XCTAssertEqual(prefs.formatPixelColor(exact), "#18A0FB")

        prefs.config.hideHexHash = true
        XCTAssertEqual(prefs.formatPixelColor(exact), "18A0FB")
    }

    // MARK: - 3. YAML Config File Persistence & Output Naming Pattern

    func testYAMLConfigPersistenceAndPatternExpansion() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("gecko_yaml_test_\(UUID().uuidString).yaml")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let prefs = AppPreferences(customConfigURL: tempURL)
        prefs.config.borderWidth = 5
        prefs.config.ocrLLMBaseURL = "https://example.com/v1"
        prefs.config.ocrLLMModel = "qwen-vl-max"
        prefs.persistToDisk()

        let rawYAML = try String(contentsOf: tempURL, encoding: .utf8)
        XCTAssertTrue(rawYAML.contains("borderWidth: 5"))
        XCTAssertTrue(rawYAML.contains("\"qwen-vl-max\""))

        let reloaded = AppPreferences(customConfigURL: tempURL)
        XCTAssertEqual(reloaded.config.borderWidth, 5)
        XCTAssertEqual(reloaded.config.ocrLLMModel, "qwen-vl-max")

        reloaded.resetSnipDefaults()
        XCTAssertEqual(reloaded.config.borderWidth, 2)

        // Pattern expansion check
        var comps = DateComponents()
        comps.year = 2026; comps.month = 12; comps.day = 28
        comps.hour = 19; comps.minute = 15; comps.second = 9
        let cal = Calendar(identifier: .gregorian)
        let fixedDate = try XCTUnwrap(cal.date(from: comps))
        let expanded = OutputNaming.expandPattern("Gecko_$yyyy-MM-dd_HH-mm-ss$.png", date: fixedDate)
        XCTAssertEqual(expanded, "Gecko_2026-12-28_19-15-09.png")
    }

    // MARK: - 4. Annotation Undo/Redo & Retina Image Compositor

    func testAnnotationHistoryAndImageCompositor() throws {
        let history = AnnotationHistory()
        XCTAssertFalse(history.canUndo)
        XCTAssertEqual(history.nextCounterNumber, 1)

        let rectItem = AnnotationItem(
            tool: .rectangle,
            style: AnnotationStyle(colorHex: "#EF4444", lineWidth: 3),
            startPoint: CGPoint(x: 20, y: 20),
            endPoint: CGPoint(x: 120, y: 90)
        )
        history.append(rectItem)
        XCTAssertTrue(history.canUndo)
        XCTAssertTrue(rectItem.hitTest(at: CGPoint(x: 20, y: 50)))
        XCTAssertFalse(rectItem.hitTest(at: CGPoint(x: 70, y: 55))) // hollow inside

        let counter1 = AnnotationItem(
            tool: .counter,
            style: AnnotationStyle(),
            startPoint: CGPoint(x: 60, y: 60),
            counterNumber: history.nextCounterNumber
        )
        history.append(counter1)
        XCTAssertEqual(history.nextCounterNumber, 2)

        let mosaicItem = AnnotationItem(
            tool: .mosaic,
            style: AnnotationStyle(mosaicEffect: .pixelate, mosaicAreaMode: .rectangle),
            startPoint: CGPoint(x: 10, y: 10),
            endPoint: CGPoint(x: 80, y: 60)
        )
        history.append(mosaicItem)
        XCTAssertEqual(history.items.count, 3)

        XCTAssertTrue(history.undo())
        XCTAssertEqual(history.items.count, 2)
        XCTAssertTrue(history.redo())
        XCTAssertEqual(history.items.count, 3)

        // Composite at 2x Retina scale (logical 200x120 -> physical 400x240)
        let base = try makeTestImage(width: 400, height: 240, text: nil)
        let composited = ImageCompositor.renderComposite(
            baseCGImage: base,
            logicalSize: NSSize(width: 200, height: 120),
            annotations: history.items
        )
        XCTAssertEqual(composited.width, 400)
        XCTAssertEqual(composited.height, 240)
    }

    // MARK: - 5. Text-to-Image & Color-Card Pin Renderer

    func testTextToImageAndColorCardPin() {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("gecko_pin_cfg_\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let prefs = AppPreferences(customConfigURL: tempURL)

        let textPin = TextToImageRenderer.render(text: "Hello Gecko\n贴图测试", prefs: prefs, scaleFactor: 2.0)
        XCTAssertNotNil(textPin)
        XCTAssertGreaterThan(textPin?.cgImage.width ?? 0, 80)

        let colorPin = TextToImageRenderer.render(text: "#18A0FB", prefs: prefs, scaleFactor: 2.0)
        XCTAssertNotNil(colorPin)
        XCTAssertEqual(colorPin?.logicalSize.width, 156)

        // Existing path on disk must be skipped when `doNotConvertFilePathsToPin` is true
        prefs.config.doNotConvertFilePathsToPin = true
        let filePathPin = TextToImageRenderer.render(text: "/bin/ls", prefs: prefs, scaleFactor: 2.0)
        XCTAssertNil(filePathPin)
    }

    // MARK: - 6. Dual-Engine OCR (Apple Vision + OpenAI Compatible Protocol)

    func testAppleVisionOCRAndOpenAIProtocolHelpers() async throws {
        // Endpoint normalization tests
        XCTAssertEqual(
            OCRService.normalizeChatCompletionsURL("https://api.openai.com")?.absoluteString,
            "https://api.openai.com/v1/chat/completions"
        )
        XCTAssertEqual(
            OCRService.normalizeChatCompletionsURL("https://api.openai.com/v1/")?.absoluteString,
            "https://api.openai.com/v1/chat/completions"
        )
        XCTAssertEqual(
            OCRService.normalizeChatCompletionsURL("https://qianfan.baidubce.com/v2")?.absoluteString,
            "https://qianfan.baidubce.com/v2/chat/completions"
        )

        // OpenAI request & response parsing tests
        let img = try makeTestImage(width: 520, height: 140, text: "Gecko Vision 2026")
        let cfg = OpenAICompatibleOCRConfig(
            baseURL: "https://api.openai.com/v1",
            apiKey: "test-key-123",
            model: "gpt-4o-mini",
            prompt: "识别图中文字"
        )
        let req = try OCRService.buildOpenAIRequest(cgImage: img, config: cfg)
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer test-key-123")
        let bodyStr = String(data: try XCTUnwrap(req.httpBody), encoding: .utf8) ?? ""
        XCTAssertTrue(bodyStr.contains("data:image/png;base64,"))
        XCTAssertTrue(bodyStr.contains("gpt-4o-mini"))

        let mockJSON = """
        {
          "choices": [
            { "message": { "role": "assistant", "content": "```\\nGecko Vision 2026\\n```" } }
          ]
        }
        """.data(using: .utf8)!
        let parsed = try OCRService.parseOpenAIChatResponse(mockJSON)
        XCTAssertEqual(parsed, "Gecko Vision 2026")

        // Real Apple Vision OCR execution on rendered image!
        let visionResult = try await OCRService.recognizeWithVision(cgImage: img, languages: ["en-US", "zh-Hans"])
        XCTAssertTrue(
            visionResult.text.contains("Gecko") && visionResult.text.contains("2026"),
            "Expected Vision OCR to recognize 'Gecko Vision 2026', got: \(visionResult.text)"
        )
    }

    // MARK: - Helper

    private func makeTestImage(width: Int, height: Int, text: String?) throws -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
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
        return try XCTUnwrap(ctx.makeImage())
    }
}
