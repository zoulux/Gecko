#!/usr/bin/env swift
import Foundation
import Vision
import AppKit
import ImageIO

// Standalone & bundled Swift OCR script powered by macOS Apple Vision framework.
// Usage:
//   ./scripts/vision_ocr.swift <image_path> [--langs zh-Hans,zh-Hant,en-US] [--fast] [--json]

struct OCRBlock: Codable {
    let text: String
    let confidence: Float
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

struct OCRScriptOutput: Codable {
    let text: String
    let blocks: [OCRBlock]
}

func parseArgs() -> (imagePath: String, languages: [String], accurate: Bool, asJSON: Bool) {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let first = args.first(where: { !$0.hasPrefix("--") }) else {
        FileHandle.standardError.write(Data("Usage: vision_ocr.swift <image_path> [--langs zh-Hans,zh-Hant,en-US] [--fast] [--json]\n".utf8))
        exit(2)
    }

    var langs = ["zh-Hans", "zh-Hant", "en-US"]
    var accurate = true
    var asJSON = false

    var i = 0
    while i < args.count {
        let arg = args[i]
        if arg == "--langs", i + 1 < args.count {
            langs = args[i + 1]
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            i += 2
            continue
        } else if arg == "--fast" {
            accurate = false
        } else if arg == "--json" {
            asJSON = true
        }
        i += 1
    }
    return (first, langs, accurate, asJSON)
}

func loadCGImage(at path: String) throws -> CGImage {
    let url = URL(fileURLWithPath: path)
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        throw NSError(domain: "GeckoVisionOCR", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "无法读取图片文件: \(path)"
        ])
    }
    return cgImage
}

/// Groups recognized observations into visual lines (top-to-bottom, left-to-right).
func assembleNaturalText(from blocks: [OCRBlock]) -> String {
    guard !blocks.isEmpty else { return "" }
    // Vision uses normalized bottom-left origin: larger y means higher on screen.
    let sortedByTop = blocks.sorted { a, b in
        let aMidY = a.y + a.height * 0.5
        let bMidY = b.y + b.height * 0.5
        let avgH = max(0.008, (a.height + b.height) * 0.5)
        if abs(aMidY - bMidY) <= avgH * 0.55 {
            return a.x < b.x
        }
        return aMidY > bMidY
    }

    var lines: [[OCRBlock]] = []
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

    let lineStrings: [String] = lines.map { lineBlocks in
        let ordered = lineBlocks.sorted { $0.x < $1.x }
        var result = ""
        var prevRight: Double? = nil
        for item in ordered {
            if let right = prevRight {
                let gap = item.x - right
                if gap > max(item.height * 0.35, 0.01) {
                    result += " "
                }
            }
            result += item.text
            prevRight = item.x + item.width
        }
        return result
    }

    return lineStrings.joined(separator: "\n")
}

do {
    let config = parseArgs()
    let cgImage = try loadCGImage(at: config.imagePath)

    let request = VNRecognizeTextRequest()
    request.recognitionLevel = config.accurate ? .accurate : .fast
    request.recognitionLanguages = config.languages
    request.usesLanguageCorrection = true
    if #available(macOS 13.0, *) {
        request.automaticallyDetectsLanguage = true
    }

    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
    try handler.perform([request])

    let observations = request.results ?? []
    let blocks: [OCRBlock] = observations.compactMap { obs in
        guard let top = obs.topCandidates(1).first else { return nil }
        let box = obs.boundingBox
        return OCRBlock(
            text: top.string,
            confidence: top.confidence,
            x: Double(box.origin.x),
            y: Double(box.origin.y),
            width: Double(box.size.width),
            height: Double(box.size.height)
        )
    }

    let text = assembleNaturalText(from: blocks)

    if config.asJSON {
        let payload = OCRScriptOutput(text: text, blocks: blocks)
        let data = try JSONEncoder().encode(payload)
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data("\n".utf8))
    } else {
        print(text)
    }
} catch {
    FileHandle.standardError.write(Data("Vision OCR Error: \(error.localizedDescription)\n".utf8))
    exit(1)
}
