import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct RecordedVideoMetadata: Sendable {
    public let durationSeconds: Double
    public let pixelSize: CGSize
    public let fileSizeBytes: Int64
}

public enum RecordingExporterError: LocalizedError {
    case invalidTimeRange
    case exportSessionCreationFailed
    case mp4ExportFailed(String)
    case gifDestinationCreationFailed
    case gifNoFramesExtracted
    case gifFinalizeFailed

    public var errorDescription: String? {
        switch self {
        case .invalidTimeRange:
            return "裁剪时间区间无效（时长需大于 0.1 秒）。"
        case .exportSessionCreationFailed:
            return "无法创建 MP4 导出会话。"
        case .mp4ExportFailed(let msg):
            return "MP4 导出失败: \(msg)"
        case .gifDestinationCreationFailed:
            return "无法创建 GIF 文件写入器。"
        case .gifNoFramesExtracted:
            return "未能从录制视频中提取到有效帧。"
        case .gifFinalizeFailed:
            return "GIF 动图编码写入失败。"
        }
    }
}

public enum RecordingExporter {

    public static func inspectVideo(at url: URL) async throws -> RecordedVideoMetadata {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        var size = CGSize(width: 640, height: 480)
        if let firstTrack = tracks.first {
            let natSize = try await firstTrack.load(.naturalSize)
            let transform = try await firstTrack.load(.preferredTransform)
            let transformed = natSize.applying(transform)
            size = CGSize(width: abs(transformed.width), height: abs(transformed.height))
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return RecordedVideoMetadata(
            durationSeconds: max(0.1, duration.seconds.isFinite ? duration.seconds : 0.1),
            pixelSize: size,
            fileSizeBytes: bytes
        )
    }

    // MARK: - MP4 Export (Zero-Reencode Fast Copy or Trimmed Passthrough)

    public static func exportMP4(
        sourceURL: URL,
        totalDuration: Double,
        trimStart: Double,
        trimEnd: Double,
        destinationURL: URL
    ) async throws {
        let clampedStart = max(0.0, trimStart)
        let clampedEnd = min(totalDuration, trimEnd)
        guard clampedEnd - clampedStart >= 0.08 else {
            throw RecordingExporterError.invalidTimeRange
        }

        try? FileManager.default.removeItem(at: destinationURL)
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        // Instant zero-copy/fast-copy when untrimmed!
        if clampedStart <= 0.05 && (totalDuration - clampedEnd) <= 0.08 {
            try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
            return
        }

        let asset = AVURLAsset(url: sourceURL)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough)
            ?? AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw RecordingExporterError.exportSessionCreationFailed
        }

        session.outputURL = destinationURL
        session.outputFileType = .mp4
        let startCM = CMTime(seconds: clampedStart, preferredTimescale: 600)
        let durationCM = CMTime(seconds: clampedEnd - clampedStart, preferredTimescale: 600)
        session.timeRange = CMTimeRange(start: startCM, duration: durationCM)

        do {
            try await session.export(to: destinationURL, as: .mp4)
            GeckoLogger.shared.log("MP4 裁剪导出完成: \(destinationURL.path) (\(String(format: "%.1fs..%.1fs", clampedStart, clampedEnd)))", level: .normal, category: "Record")
        } catch {
            throw RecordingExporterError.mp4ExportFailed(error.localizedDescription)
        }
    }

    // MARK: - Animated GIF Export (Configurable FPS, Scale %, and Optional Progress Bar!)

    public static func exportGIF(
        sourceURL: URL,
        totalDuration: Double,
        trimStart: Double,
        trimEnd: Double,
        fps: Int,
        scalePercent: Int,
        showProgressBar: Bool,
        destinationURL: URL,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        let clampedStart = max(0.0, trimStart)
        let clampedEnd = min(totalDuration, trimEnd)
        let clipDuration = clampedEnd - clampedStart
        guard clipDuration >= 0.08 else {
            throw RecordingExporterError.invalidTimeRange
        }

        let targetFPS = max(4, min(30, fps))
        let frameDelay = 1.0 / Double(targetFPS)
        let frameCount = max(1, min(600, Int(ceil(clipDuration * Double(targetFPS)))))

        let meta = try await inspectVideo(at: sourceURL)
        let scaleRatio = CGFloat(max(20, min(100, scalePercent))) / 100.0
        let maxW = max(32, round(meta.pixelSize.width * scaleRatio))
        let maxH = max(32, round(meta.pixelSize.height * scaleRatio))

        let asset = AVURLAsset(url: sourceURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxW, height: maxH)
        let tolerance = CMTime(seconds: frameDelay * 0.45, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        var extractedFrames: [CGImage] = []
        extractedFrames.reserveCapacity(frameCount)

        for i in 0..<frameCount {
            let t = min(clampedEnd, clampedStart + Double(i) * frameDelay)
            let cmTime = CMTime(seconds: t, preferredTimescale: 600)
            if let result = try? await generator.image(at: cmTime) {
                let cg = result.image
                if showProgressBar && frameCount > 1 {
                    let progress = CGFloat(i) / CGFloat(frameCount - 1)
                    extractedFrames.append(overlayProgressBar(on: cg, progress: progress))
                } else {
                    extractedFrames.append(cg)
                }
            } else if let prev = extractedFrames.last {
                extractedFrames.append(prev)
            }
            onProgress?(Double(i + 1) / Double(frameCount) * 0.80)
        }

        guard !extractedFrames.isEmpty else {
            throw RecordingExporterError.gifNoFramesExtracted
        }

        try? FileManager.default.removeItem(at: destinationURL)
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        guard let dest = CGImageDestinationCreateWithURL(
            destinationURL as CFURL,
            UTType.gif.identifier as CFString,
            extractedFrames.count,
            nil
        ) else {
            throw RecordingExporterError.gifDestinationCreationFailed
        }

        let fileProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0
            ]
        ]
        CGImageDestinationSetProperties(dest, fileProps as CFDictionary)

        let frameProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: frameDelay,
                kCGImagePropertyGIFUnclampedDelayTime: frameDelay
            ]
        ]

        for (idx, frame) in extractedFrames.enumerated() {
            CGImageDestinationAddImage(dest, frame, frameProps as CFDictionary)
            if idx % 5 == 0 {
                onProgress?(0.80 + (Double(idx + 1) / Double(extractedFrames.count)) * 0.20)
            }
        }

        guard CGImageDestinationFinalize(dest) else {
            throw RecordingExporterError.gifFinalizeFailed
        }
        GeckoLogger.shared.log(
            "GIF 动图导出完成: \(destinationURL.path), frames=\(extractedFrames.count), fps=\(targetFPS), scale=\(scalePercent)%",
            level: .normal,
            category: "Record"
        )
        onProgress?(1.0)
    }

    /// Draws PixPin's sleek bottom progress bar on GIF frames so viewers can tell playback position.
    private static func overlayProgressBar(on cgImage: CGImage, progress: CGFloat) -> CGImage {
        let w = cgImage.width
        let h = cgImage.height
        let space = cgImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return cgImage
        }

        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        let barH = max(3, min(8, CGFloat(h) * 0.012))
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.28).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: CGFloat(w), height: barH))

        ctx.setFillColor(NSColor(srgbRed: 0.094, green: 0.627, blue: 0.984, alpha: 0.95).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: max(2, CGFloat(w) * max(0, min(1, progress))), height: barH))

        return ctx.makeImage() ?? cgImage
    }
}
