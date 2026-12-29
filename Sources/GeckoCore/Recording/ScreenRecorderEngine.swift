import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

public struct RecordingCaptureOptions: Sendable {
    public var fps: Int
    public var quality: RecordingQualityOption
    public var showCursor: Bool
    public var captureSystemAudio: Bool
    public var captureMicrophone: Bool

    public init(
        fps: Int = 24,
        quality: RecordingQualityOption = .high,
        showCursor: Bool = true,
        captureSystemAudio: Bool = false,
        captureMicrophone: Bool = false
    ) {
        self.fps = max(5, min(60, fps))
        self.quality = quality
        self.showCursor = showCursor
        self.captureSystemAudio = captureSystemAudio
        self.captureMicrophone = captureMicrophone
    }
}

public enum ScreenRecorderError: LocalizedError {
    case noMatchingDisplay
    case invalidSelectionSize
    case writerSetupFailed(String)
    case noFramesCaptured

    public var errorDescription: String? {
        switch self {
        case .noMatchingDisplay:
            return "未找到录制区域所在的显示器。"
        case .invalidSelectionSize:
            return "录制区域尺寸过小（至少需要 16 × 16 像素）。"
        case .writerSetupFailed(let detail):
            return "视频编码器初始化失败: \(detail)"
        case .noFramesCaptured:
            return "未采集到有效的视频画面，请确认已授予屏幕录制权限。"
        }
    }
}

/// Hardware-accelerated regional screen + system audio + microphone recorder
/// powered by `ScreenCaptureKit` (`SCStream`) and `AVAssetWriter` (H.264 MP4).
public final class ScreenRecorderEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let writerQueue = DispatchQueue(label: "com.gecko.screenrecorder.writer", qos: .userInitiated)

    private var stream: SCStream?
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var systemAudioInput: AVAssetWriterInput?
    private var micAudioInput: AVAssetWriterInput?

    public let outputURL: URL
    public private(set) var outputPixelSize: CGSize = .zero

    // Timing & Pause/Resume state (guarded by writerQueue)
    private var sessionStarted: Bool = false
    private var isPausedInternal: Bool = false
    private var pauseBeganPTS: CMTime?
    private var accumulatedPauseOffset: CMTime = .zero
    private var firstVideoPTS: CMTime?
    private var lastAppendedVideoPTS: CMTime = .zero
    private var lastValidPixelBuffer: CVPixelBuffer?
    private var isStopping: Bool = false

    public var onStreamError: ((Error) -> Void)?

    public override init() {
        let tempDir = FileManager.default.temporaryDirectory
        self.outputURL = tempDir.appendingPathComponent("gecko_rec_\(UUID().uuidString).mp4")
        super.init()
    }

    @MainActor
    public func start(
        regionGlobalAppKitRect: NSRect,
        excludedWindowNumbers: Set<Int>,
        options: RecordingCaptureOptions
    ) async throws {
        let screens = NSScreen.screens
        guard let targetScreen = screens.first(where: { $0.frame.contains(NSPoint(x: regionGlobalAppKitRect.midX, y: regionGlobalAppKitRect.midY)) })
            ?? screens.first(where: { !$0.frame.intersection(regionGlobalAppKitRect).isNull }),
              let screenNum = targetScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            throw ScreenRecorderError.noMatchingDisplay
        }

        let displayID = CGDirectDisplayID(screenNum.uint32Value)
        let screenFrame = targetScreen.frame
        let scale = targetScreen.backingScaleFactor
        let clipped = regionGlobalAppKitRect.intersection(screenFrame)
        guard !clipped.isNull, clipped.width >= 16, clipped.height >= 16 else {
            throw ScreenRecorderError.invalidSelectionSize
        }

        let shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scDisplay = shareable.displays.first(where: { $0.displayID == displayID }) else {
            throw ScreenRecorderError.noMatchingDisplay
        }

        // Exclude Gecko's recording border & control bar windows so output video is 100% clean!
        let excludedSCWindows = shareable.windows.filter { excludedWindowNumbers.contains(Int($0.windowID)) }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedSCWindows)

        // Display-local CoreGraphics top-left coordinates for `sourceRect`
        let localX = clipped.minX - screenFrame.minX
        let localTopY = screenFrame.maxY - clipped.maxY
        let sourceRect = CGRect(x: localX, y: localTopY, width: clipped.width, height: clipped.height)

        // H.264 YUV 4:2:0 requires even pixel dimensions!
        let rawPxW = Int(round(clipped.width * scale))
        let rawPxH = Int(round(clipped.height * scale))
        let evenW = max(16, rawPxW & ~1)
        let evenH = max(16, rawPxH & ~1)
        self.outputPixelSize = CGSize(width: evenW, height: evenH)

        let streamConfig = SCStreamConfiguration()
        streamConfig.sourceRect = sourceRect
        streamConfig.width = evenW
        streamConfig.height = evenH
        streamConfig.pixelFormat = kCVPixelFormatType_32BGRA
        streamConfig.showsCursor = options.showCursor
        streamConfig.scalesToFit = false
        streamConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.fps))
        streamConfig.queueDepth = 6

        if options.captureSystemAudio {
            streamConfig.capturesAudio = true
            streamConfig.excludesCurrentProcessAudio = true
            streamConfig.sampleRate = 48000
            streamConfig.channelCount = 2
        } else {
            streamConfig.capturesAudio = false
        }

        var micEnabled = false
        if options.captureMicrophone {
            if #available(macOS 15.0, *) {
                let authStatus = AVCaptureDevice.authorizationStatus(for: .audio)
                if authStatus == .notDetermined {
                    _ = await AVCaptureDevice.requestAccess(for: .audio)
                }
                if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
                    streamConfig.captureMicrophone = true
                    micEnabled = true
                }
            }
        }

        try setupAssetWriter(
            pixelWidth: evenW,
            pixelHeight: evenH,
            fps: options.fps,
            quality: options.quality,
            includeSystemAudio: options.captureSystemAudio,
            includeMicAudio: micEnabled
        )

        let newStream = SCStream(filter: filter, configuration: streamConfig, delegate: self)
        try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: writerQueue)
        if options.captureSystemAudio {
            try newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: writerQueue)
        }
        if micEnabled {
            if #available(macOS 15.0, *) {
                try newStream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: writerQueue)
            }
        }

        self.stream = newStream
        GeckoLogger.shared.log(
            "启动 ScreenCaptureKit 录屏流: \(evenW)x\(evenH)px @ \(options.fps)fps, cursor=\(options.showCursor), sysAudio=\(options.captureSystemAudio), mic=\(micEnabled), excludedWins=\(excludedSCWindows.count)",
            level: .normal,
            category: "Record"
        )
        try await newStream.startCapture()
    }

    private func setupAssetWriter(
        pixelWidth: Int,
        pixelHeight: Int,
        fps: Int,
        quality: RecordingQualityOption,
        includeSystemAudio: Bool,
        includeMicAudio: Bool
    ) throws {
        try? FileManager.default.removeItem(at: outputURL)
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)

        let targetBitrate = max(
            1_200_000,
            Int(Double(pixelWidth * pixelHeight * fps) * quality.bitsPerPixelFactor)
        )
        let compressionProps: [String: Any] = [
            AVVideoAverageBitRateKey: targetBitrate,
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
        ]
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: pixelWidth,
            AVVideoHeightKey: pixelHeight,
            AVVideoCompressionPropertiesKey: compressionProps
        ]

        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true

        let adaptorAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: pixelWidth,
            kCVPixelBufferHeightKey as String: pixelHeight
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: vInput,
            sourcePixelBufferAttributes: adaptorAttrs
        )

        guard writer.canAdd(vInput) else {
            throw ScreenRecorderError.writerSetupFailed("无法添加 H.264 视频输入轨")
        }
        writer.add(vInput)
        self.videoInput = vInput
        self.pixelBufferAdaptor = adaptor

        let audioSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48000,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: 128_000
        ]

        if includeSystemAudio {
            let sysInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            sysInput.expectsMediaDataInRealTime = true
            if writer.canAdd(sysInput) {
                writer.add(sysInput)
                self.systemAudioInput = sysInput
            }
        }

        if includeMicAudio {
            let micInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            micInput.expectsMediaDataInRealTime = true
            if writer.canAdd(micInput) {
                writer.add(micInput)
                self.micAudioInput = micInput
            }
        }

        guard writer.startWriting() else {
            throw ScreenRecorderError.writerSetupFailed(writer.error?.localizedDescription ?? "startWriting 失败")
        }
        self.assetWriter = writer
    }

    public func setPaused(_ paused: Bool) {
        writerQueue.async { [weak self] in
            guard let self = self else { return }
            self.isPausedInternal = paused
            if !paused {
                // Next incoming buffer will compute pause delta and clear `pauseBeganPTS`
            }
        }
    }

    public func stop() async throws -> URL {
        let activeStream = self.stream
        self.stream = nil
        if let s = activeStream {
            try? await s.stopCapture()
        }

        return try await withCheckedThrowingContinuation { continuation in
            writerQueue.async { [weak self] in
                guard let self = self else {
                    continuation.resume(throwing: ScreenRecorderError.noFramesCaptured)
                    return
                }
                self.isStopping = true

                guard let writer = self.assetWriter, self.sessionStarted else {
                    self.assetWriter?.cancelWriting()
                    continuation.resume(throwing: ScreenRecorderError.noFramesCaptured)
                    return
                }

                // Append one final trailing frame if screen was static at the end so video duration matches wall-clock timer!
                if let lastPB = self.lastValidPixelBuffer,
                   let adaptor = self.pixelBufferAdaptor,
                   let vIn = self.videoInput,
                   vIn.isReadyForMoreMediaData {
                    let tailPTS = CMTimeAdd(self.lastAppendedVideoPTS, CMTime(value: 1, timescale: 30))
                    _ = adaptor.append(lastPB, withPresentationTime: tailPTS)
                }

                self.videoInput?.markAsFinished()
                self.systemAudioInput?.markAsFinished()
                self.micAudioInput?.markAsFinished()

                let outURL = self.outputURL
                writer.finishWriting {
                    if writer.status == .completed {
                        GeckoLogger.shared.log("录屏编码完成: \(outURL.lastPathComponent)", level: .normal, category: "Record")
                        continuation.resume(returning: outURL)
                    } else {
                        continuation.resume(
                            throwing: ScreenRecorderError.writerSetupFailed(
                                writer.error?.localizedDescription ?? "finishWriting status=\(writer.status.rawValue)"
                            )
                        )
                    }
                }
            }
        }
    }

    public func discard() async {
        let activeStream = self.stream
        self.stream = nil
        if let s = activeStream {
            try? await s.stopCapture()
        }
        writerQueue.sync {
            isStopping = true
            assetWriter?.cancelWriting()
            assetWriter = nil
        }
        try? FileManager.default.removeItem(at: outputURL)
    }

    // MARK: - SCStreamOutput & SCStreamDelegate

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            self?.onStreamError?(error)
        }
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
        guard !isStopping, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        guard let writer = assetWriter, writer.status == .writing else { return }

        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard rawPTS.isValid && !rawPTS.isIndefinite else { return }

        // Pause / Resume PTS offset handling
        if isPausedInternal {
            if pauseBeganPTS == nil {
                pauseBeganPTS = rawPTS
            }
            return
        } else if let pauseStart = pauseBeganPTS {
            let pauseDelta = CMTimeSubtract(rawPTS, pauseStart)
            if pauseDelta.seconds > 0 {
                accumulatedPauseOffset = CMTimeAdd(accumulatedPauseOffset, pauseDelta)
            }
            pauseBeganPTS = nil
        }

        let adjustedPTS = CMTimeSubtract(rawPTS, accumulatedPauseOffset)

        switch outputType {
        case .screen:
            guard Self.isCompleteScreenFrame(sampleBuffer),
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
                return
            }

            if !sessionStarted {
                writer.startSession(atSourceTime: adjustedPTS)
                sessionStarted = true
                firstVideoPTS = adjustedPTS
            }

            guard adjustedPTS >= lastAppendedVideoPTS else { return }
            if let vInput = videoInput, let adaptor = pixelBufferAdaptor, vInput.isReadyForMoreMediaData {
                let targetPTS = (adjustedPTS == lastAppendedVideoPTS && firstVideoPTS != adjustedPTS)
                    ? CMTimeAdd(lastAppendedVideoPTS, CMTime(value: 1, timescale: 600))
                    : adjustedPTS
                if adaptor.append(pixelBuffer, withPresentationTime: targetPTS) {
                    lastAppendedVideoPTS = targetPTS
                    lastValidPixelBuffer = pixelBuffer
                }
            }

        case .audio:
            guard sessionStarted, let sysIn = systemAudioInput, sysIn.isReadyForMoreMediaData else { return }
            if let retimed = Self.copySampleBuffer(sampleBuffer, offsetBy: accumulatedPauseOffset) {
                _ = sysIn.append(retimed)
            }

        case .microphone:
            guard sessionStarted, let micIn = micAudioInput, micIn.isReadyForMoreMediaData else { return }
            if let retimed = Self.copySampleBuffer(sampleBuffer, offsetBy: accumulatedPauseOffset) {
                _ = micIn.append(retimed)
            }

        @unknown default:
            break
        }
    }

    private static func isCompleteScreenFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let attachments = attachmentsArray.first,
              let rawStatus = attachments[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus) else {
            return false
        }
        return status == .complete
    }

    private static func copySampleBuffer(_ sampleBuffer: CMSampleBuffer, offsetBy pauseOffset: CMTime) -> CMSampleBuffer? {
        guard pauseOffset.seconds > 0.0001 else { return sampleBuffer }
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        guard count > 0 else { return sampleBuffer }

        var timingInfos = [CMSampleTimingInfo](
            repeating: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid),
            count: count
        )
        CMSampleBufferGetSampleTimingInfoArray(sampleBuffer, entryCount: count, arrayToFill: &timingInfos, entriesNeededOut: nil)

        for i in 0..<timingInfos.count {
            if timingInfos[i].presentationTimeStamp.isValid {
                timingInfos[i].presentationTimeStamp = CMTimeSubtract(timingInfos[i].presentationTimeStamp, pauseOffset)
            }
            if timingInfos[i].decodeTimeStamp.isValid {
                timingInfos[i].decodeTimeStamp = CMTimeSubtract(timingInfos[i].decodeTimeStamp, pauseOffset)
            }
        }

        var copied: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: count,
            sampleTimingArray: &timingInfos,
            sampleBufferOut: &copied
        )
        return copied
    }
}
