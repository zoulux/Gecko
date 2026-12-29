import AppKit
import Carbon
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import SwiftUI

/// Embedded secondary Long Screenshot Toolbar rendered directly underneath the primary Screenshot Toolbar
/// inside `SnipToolbarSwiftUIView` (zero page jump, Row 1 primary screenshot toolbar stays motionless!).
public struct EmbeddedLongShotToolbarRow: View {
    @ObservedObject var vm: LongShotPreviewViewModel
    @ObservedObject private var prefs = AppPreferences.shared

    private let accentGreen = Color(red: 0.16, green: 0.78, blue: 0.44)

    public init(vm: LongShotPreviewViewModel) {
        self.vm = vm
    }

    public var body: some View {
        HStack(spacing: 8) {
            // 1. Vertical vs Horizontal direction toggle
            HStack(spacing: 3) {
                directionChip(.vertical, icon: "arrow.up.and.down", title: tr("纵向", "Vert"))
                directionChip(.horizontal, icon: "arrow.left.and.right", title: tr("横向", "Horiz"))
            }
            .fixedSize()

            barDivider

            // 2. Auto-scroll (`A`) button + speed selector
            Button {
                vm.onToggleAutoScroll?()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: vm.isAutoScrolling ? "stop.fill" : "play.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text(vm.isAutoScrolling ? tr("停止滚屏 (A)", "Stop Scroll (A)") : tr("自动滚屏 (A)", "Auto Scroll (A)"))
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .foregroundColor(.white)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(vm.isAutoScrolling ? Color.orange.opacity(0.42) : accentGreen.opacity(0.32))
                )
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help(tr("开启或停止自动匀速滚屏拼接 (快捷键 A)；也可直接手动滚动触控板/鼠标滚轮", "Start/stop automatic scrolling (Shortcut A); or scroll manually with trackpad/wheel"))

            Menu {
                Button { vm.autoScrollSpeed = 1 } label: {
                    HStack { Text(tr("慢速", "Slow")); if vm.autoScrollSpeed == 1 { Image(systemName: "checkmark") } }
                }
                Button { vm.autoScrollSpeed = 2 } label: {
                    HStack { Text(tr("中速 (推荐)", "Medium")); if vm.autoScrollSpeed == 2 { Image(systemName: "checkmark") } }
                }
                Button { vm.autoScrollSpeed = 3 } label: {
                    HStack { Text(tr("快速", "Fast")); if vm.autoScrollSpeed == 3 { Image(systemName: "checkmark") } }
                }
            } label: {
                Text(speedTitle)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white.opacity(0.84))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.09)))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(tr("调节自动滚屏速度", "Auto-scroll speed"))

            barDivider

            // 3. Live dimensions readout
            Text(vm.dimensionsBadge)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundColor(.white.opacity(0.82))
                .fixedSize()

            Button {
                vm.onResetStitching?()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 11.5, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .foregroundColor(.white.opacity(0.78))
            }
            .buttonStyle(.plain)
            .help(tr("清空已拼接画面并重新开始", "Reset stitched image"))

            Button {
                vm.onCopyLongImage?()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .bold))
                    Text(tr("完成", "Done"))
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .foregroundColor(.white)
                .background(RoundedRectangle(cornerRadius: 5).fill(accentGreen))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help(tr("完成拼接并复制长图到剪贴板 (Enter)；也可直接点上方贴图/保存/OCR", "Finish & copy stitched long image (Enter); or click Pin / Save / OCR above"))

            Button {
                vm.onCloseLongShot?()
            } label: {
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 22, height: 24)
                    .foregroundColor(.white.opacity(0.68))
            }
            .buttonStyle(.plain)
            .help(tr("收起长截图工具栏 (Esc)", "Collapse Long Screenshot bar (Esc)"))
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(red: 0.16, green: 0.165, blue: 0.18).opacity(0.96))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.white.opacity(0.15), lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.35), radius: 5, x: 0, y: 2)
        .fixedSize(horizontal: true, vertical: true)
    }

    private var speedTitle: String {
        switch vm.autoScrollSpeed {
        case 1: return tr("慢速", "Slow")
        case 3: return tr("快速", "Fast")
        default: return tr("中速", "Med")
        }
    }

    private func directionChip(_ dir: LongShotDirection, icon: String, title: String) -> some View {
        let selected = (vm.direction == dir)
        return Button {
            if vm.direction != dir {
                vm.onToggleDirection?(dir)
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(RoundedRectangle(cornerRadius: 4).fill(selected ? accentGreen.opacity(0.42) : Color.white.opacity(0.10)))
            .foregroundColor(.white)
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private var barDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.22))
            .frame(width: 1, height: 15)
            .padding(.horizontal, 2)
    }
}

// MARK: - SCStream Output Bridge for Long Screenshot

private final class LongShotStreamOutputBridge: NSObject, SCStreamOutput, SCStreamDelegate {
    var onVideoBuffer: ((CMSampleBuffer) -> Void)?
    var onStreamStopped: ((Error) -> Void)?

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
        guard outputType == .screen, sampleBuffer.isValid else { return }
        onVideoBuffer?(sampleBuffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStreamStopped?(error)
    }
}

// MARK: - LongScreenshotController

@MainActor
public final class LongScreenshotController {
    public static let shared = LongScreenshotController()

    public let vm = LongShotPreviewViewModel()
    public private(set) var isSessionActive: Bool = false
    public private(set) var regionGlobalRect: NSRect = .zero

    public var onRequestPin: ((CGImage, NSRect) -> Void)?
    public var onRequestSave: ((CGImage) -> Void)?
    public var onRequestCopyAndExit: ((CGImage) -> Void)?
    public var onRequestCloseBar: (() -> Void)?

    private let stitchQueue = DispatchQueue(label: "com.gecko.longshot.stitch", qos: .userInteractive)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    /// Exclusively accessed on `stitchQueue` for lock-free thread safety.
    private nonisolated(unsafe) var stitcher = ScrollingStitcher(direction: .vertical)

    private var stream: SCStream?
    private var streamOutput: LongShotStreamOutputBridge?
    private var autoScrollTask: Task<Void, Never>?
    private var lastStitchedGrowthTime: Date = Date()
    private var autoScrollStartTime: Date = Date()

    private init() {
        wireViewModelCallbacks()
    }

    private func wireViewModelCallbacks() {
        vm.onToggleDirection = { [weak self] newDir in
            guard let self = self, self.isSessionActive else { return }
            self.stopAutoScroll()
            self.vm.direction = newDir
            self.resetStitcherAndRecapture()
        }
        vm.onToggleAutoScroll = { [weak self] in
            self?.toggleAutoScroll()
        }
        vm.onResetStitching = { [weak self] in
            self?.stopAutoScroll()
            self?.resetStitcherAndRecapture()
        }
        vm.onTrimChanged = { [weak self] in
            self?.refreshRenderedPreview()
        }
        vm.onPinLongImage = { [weak self] in
            guard let self = self, let img = self.currentFinalCGImage() else { return }
            self.stopAutoScroll()
            self.onRequestPin?(img, self.regionGlobalRect)
        }
        vm.onSaveLongImage = { [weak self] in
            guard let self = self, let img = self.currentFinalCGImage() else { return }
            self.stopAutoScroll()
            self.onRequestSave?(img)
        }
        vm.onCopyLongImage = { [weak self] in
            guard let self = self, let img = self.currentFinalCGImage() else { return }
            self.stopAutoScroll()
            self.onRequestCopyAndExit?(img)
        }
        vm.onCloseLongShot = { [weak self] in
            self?.stopSession()
            self?.onRequestCloseBar?()
        }
    }

    public func startSession(region: NSRect) {
        stopSession()
        self.regionGlobalRect = region.integral
        self.isSessionActive = true

        vm.direction = .vertical
        vm.previewCGImage = nil
        vm.pixelWidth = 0
        vm.pixelHeight = 0
        vm.frameCount = 0
        vm.trimStartRatio = 0.0
        vm.trimEndRatio = 1.0
        vm.showTrimSliders = false
        vm.isAutoScrolling = false
        vm.statusHint = tr("请滚动鼠标滚轮/触控板，或按 A 自动滚屏", "Scroll trackpad/wheel, or press A for Auto-Scroll")

        let dir = vm.direction
        stitchQueue.sync {
            self.stitcher = ScrollingStitcher(direction: dir)
        }

        LongScreenshotPreviewPanelController.shared.present(viewModel: vm, alongside: regionGlobalRect)
        startLiveRegionStream(for: regionGlobalRect)
    }

    public func stopSession() {
        stopAutoScroll()
        isSessionActive = false
        if let activeStream = stream {
            stream = nil
            streamOutput = nil
            Task { try? await activeStream.stopCapture() }
        }
        LongScreenshotPreviewPanelController.shared.dismiss()
    }

    public func repositionPreview(alongside newRect: NSRect) {
        guard isSessionActive else { return }
        LongScreenshotPreviewPanelController.shared.reposition(alongside: newRect)
    }

    /// Synchronously produces the current full-resolution stitched (and trimmed) `CGImage` for Copy / Save / Pin / OCR!
    public func currentFinalCGImage() -> CGImage? {
        let sRatio = vm.trimStartRatio
        let eRatio = vm.trimEndRatio
        return stitchQueue.sync {
            stitcher.renderStitchedImage(trimStartRatio: sRatio, trimEndRatio: eRatio)
        }
    }

    private func resetStitcherAndRecapture() {
        let dir = vm.direction
        vm.trimStartRatio = 0.0
        vm.trimEndRatio = 1.0
        vm.previewCGImage = nil
        vm.frameCount = 0
        vm.statusHint = (dir == .vertical)
            ? tr("请向下滚动滚轮/触控板，或按 A 自动滚屏", "Scroll down, or press A for Auto-Scroll")
            : tr("请向右横向滚动，或按 A 自动横向滚屏", "Scroll horizontally, or press A for Auto-Scroll")
        stitchQueue.sync {
            self.stitcher = ScrollingStitcher(direction: dir)
        }
    }

    private func refreshRenderedPreview() {
        let sRatio = vm.trimStartRatio
        let eRatio = vm.trimEndRatio
        stitchQueue.async { [weak self] in
            guard let self = self else { return }
            let rendered = self.stitcher.renderStitchedImage(trimStartRatio: sRatio, trimEndRatio: eRatio)
            let frames = self.stitcher.stitchedFrameCount
            Task { @MainActor [weak self] in
                guard let self = self, self.isSessionActive, let img = rendered else { return }
                self.vm.previewCGImage = img
                self.vm.pixelWidth = img.width
                self.vm.pixelHeight = img.height
                self.vm.frameCount = frames
            }
        }
    }

    // MARK: - Live ScreenCaptureKit Stream (Excludes All Gecko Windows & Mouse Cursor!)

    private func startLiveRegionStream(for rect: NSRect) {
        let screens = NSScreen.screens
        guard let targetScreen = screens.first(where: { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) })
            ?? screens.first(where: { !$0.frame.intersection(rect).isNull }),
              let screenNum = targetScreen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return
        }

        let displayID = CGDirectDisplayID(screenNum.uint32Value)
        let screenFrame = targetScreen.frame
        let scale = targetScreen.backingScaleFactor
        let clipped = rect.intersection(screenFrame)
        guard !clipped.isNull, clipped.width >= 20, clipped.height >= 20 else { return }

        Task { @MainActor in
            do {
                let shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard self.isSessionActive,
                      let scDisplay = shareable.displays.first(where: { $0.displayID == displayID }) else {
                    return
                }

                // Exclude Gecko's entire application process so overlays, toolbars, and side preview never pollute stitching!
                let myPID = ProcessInfo.processInfo.processIdentifier
                let excludedApps = shareable.applications.filter { $0.processID == myPID }
                let filter = SCContentFilter(display: scDisplay, excludingApplications: excludedApps, exceptingWindows: [])

                let localX = clipped.minX - screenFrame.minX
                let localTopY = screenFrame.maxY - clipped.maxY
                let sourceRect = CGRect(x: localX, y: localTopY, width: clipped.width, height: clipped.height)

                let pxW = max(16, Int(round(clipped.width * scale)))
                let pxH = max(16, Int(round(clipped.height * scale)))

                let cfg = SCStreamConfiguration()
                cfg.sourceRect = sourceRect
                cfg.width = pxW
                cfg.height = pxH
                cfg.pixelFormat = kCVPixelFormatType_32BGRA
                cfg.showsCursor = false
                cfg.scalesToFit = false
                cfg.capturesAudio = false
                cfg.minimumFrameInterval = CMTime(value: 1, timescale: 15) // 15 FPS high-responsiveness sampling
                cfg.queueDepth = 4

                let bridge = LongShotStreamOutputBridge()
                bridge.onVideoBuffer = { [weak self] sampleBuffer in
                    self?.handleIncomingStreamBuffer(sampleBuffer)
                }
                bridge.onStreamStopped = { [weak self] err in
                    Task { @MainActor in
                        GeckoLogger.shared.log("LongShot stream stopped: \(err.localizedDescription)", level: .verbose, category: "LongShot")
                        self?.stopAutoScroll()
                    }
                }

                let scStream = SCStream(filter: filter, configuration: cfg, delegate: bridge)
                try scStream.addStreamOutput(bridge, type: .screen, sampleHandlerQueue: self.stitchQueue)
                try await scStream.startCapture()
                self.streamOutput = bridge
                self.stream = scStream
            } catch {
                GeckoLogger.shared.log("Failed to start LongShot stream: \(error.localizedDescription)", level: .normal, category: "LongShot")
            }
        }
    }

    nonisolated private func handleIncomingStreamBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImg = CIImage(cvPixelBuffer: pixelBuffer)
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        guard w >= 16, h >= 16,
              let cgImage = ciContext.createCGImage(ciImg, from: CGRect(x: 0, y: 0, width: w, height: h)) else {
            return
        }

        let outcome = stitcher.appendFrame(cgImage)
        switch outcome {
        case .initialized, .appended:
            let preview = stitcher.renderStitchedImage()
            let count = stitcher.stitchedFrameCount
            Task { @MainActor [weak self] in
                guard let self = self, self.isSessionActive, let img = preview else { return }
                self.lastStitchedGrowthTime = Date()
                let sRatio = self.vm.trimStartRatio
                let eRatio = self.vm.trimEndRatio
                if sRatio > 0.001 || eRatio < 0.999 {
                    self.refreshRenderedPreview()
                } else {
                    self.vm.previewCGImage = img
                    self.vm.pixelWidth = img.width
                    self.vm.pixelHeight = img.height
                    self.vm.frameCount = count
                }
                if count > 1 && !self.vm.isAutoScrolling {
                    self.vm.statusHint = tr("正在实时拼接... 按 Enter 完成", "Stitching live... Press Enter when done")
                }
            }

        case .overlapLost:
            Task { @MainActor [weak self] in
                guard let self = self, self.isSessionActive else { return }
                self.vm.statusHint = tr("滚动较快，请稍微放慢滚轮速度", "Scrolling too fast—slow down slightly")
            }

        case .reachedMaxLimit:
            Task { @MainActor [weak self] in
                guard let self = self, self.isSessionActive else { return }
                self.stopAutoScroll()
                self.vm.statusHint = tr("已达最大长图拼接高度上限", "Reached maximum stitched length")
            }

        case .unchanged, .scrolledBackward:
            break
        }
    }

    // MARK: - Auto-Scroll (`A` Key) via Synthetic Smooth Pixel Wheel Events

    public func toggleAutoScroll() {
        guard isSessionActive else { return }
        if vm.isAutoScrolling {
            stopAutoScroll()
            vm.statusHint = tr("已暂停滚屏 · 按 Enter 完成复制", "Scroll paused · Press Enter to finish")
            return
        }

        // Auto-Scroll injects synthetic wheel events, which requires macOS Accessibility permission.
        // Manual trackpad/mouse-wheel scrolling requires ZERO Accessibility permission!
        if !PermissionsManager.hasAccessibilityPermission {
            let alert = NSAlert()
            alert.messageText = tr("「自动滚屏」需要开启辅助功能权限", "Accessibility Permission Required for Auto-Scroll")
            alert.informativeText = tr(
                "你现在无需此权限即可直接用触控板或鼠标滚轮手动滚动完成长截图；若希望由 Gecko 自动匀速代滚页面，请在「系统设置 → 隐私与安全性 → 辅助功能」中勾选 Gecko。",
                "Manual trackpad or mouse-wheel scrolling works right now without this permission. To let Gecko automatically scroll windows for you, enable Gecko in System Settings → Privacy & Security → Accessibility."
            )
            alert.addButton(withTitle: tr("授权辅助功能", "Open Accessibility Settings"))
            alert.addButton(withTitle: tr("继续手动滚动", "Scroll Manually"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                PermissionsManager.requestAccessibilityPermission(prompt: true)
                PermissionsManager.openAccessibilitySettings()
            }
            return
        }

        // Move cursor inside the center of `regionGlobalRect` if currently outside so wheel events hit the target scroll view!
        let centerAppKit = NSPoint(x: regionGlobalRect.midX, y: regionGlobalRect.midY)
        if !regionGlobalRect.insetBy(dx: 8, dy: 8).contains(NSEvent.mouseLocation) {
            let cgTarget = CoordinateConverter.appKitPointToCG(centerAppKit)
            CGWarpMouseCursorPosition(cgTarget)
        }

        vm.isAutoScrolling = true
        vm.statusHint = tr("正在自动匀速滚屏... (按 A 停止)", "Auto-scrolling... (Press A to stop)")
        autoScrollStartTime = Date()
        lastStitchedGrowthTime = Date()

        autoScrollTask?.cancel()
        autoScrollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self = self, self.isSessionActive, self.vm.isAutoScrolling else { return }

                let pxPerTick: Int32
                switch self.vm.autoScrollSpeed {
                case 1:  pxPerTick = -5
                case 3:  pxPerTick = -14
                default: pxPerTick = -9
                }

                if self.vm.direction == .vertical {
                    if let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: pxPerTick, wheel2: 0, wheel3: 0) {
                        ev.post(tap: .cghidEventTap)
                    }
                } else {
                    if let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: pxPerTick, wheel3: 0) {
                        ev.post(tap: .cghidEventTap)
                    }
                }

                // Auto-stop when scroll reaches bottom/end (no new pixels stitched for 1.4s after initial 0.7s warmup)
                let now = Date()
                if now.timeIntervalSince(self.autoScrollStartTime) > 0.75 &&
                   now.timeIntervalSince(self.lastStitchedGrowthTime) > 1.45 {
                    self.stopAutoScroll()
                    self.vm.statusHint = tr("✓ 已到达滚动底部", "✓ Reached end of scrollable area")
                    return
                }

                try? await Task.sleep(nanoseconds: 33_000_000) // ~30 Hz smooth pixel scroll
            }
        }
    }

    public func stopAutoScroll() {
        autoScrollTask?.cancel()
        autoScrollTask = nil
        if vm.isAutoScrolling {
            vm.isAutoScrolling = false
        }
    }
}
