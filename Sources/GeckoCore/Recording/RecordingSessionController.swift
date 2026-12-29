import AppKit
import Carbon
import Combine
import SwiftUI

public enum RecordingLifecycleState: Equatable {
    case idle
    case ready
    case countdown(remaining: Int)
    case recording
    case paused
    case finalizing
}

@MainActor
public final class RecordingHUDViewModel: ObservableObject {
    @Published public var state: RecordingLifecycleState = .idle
    @Published public var fps: Int = 24
    @Published public var showCursor: Bool = true
    @Published public var showClickHighlight: Bool = true
    @Published public var captureSystemAudio: Bool = false
    @Published public var captureMicrophone: Bool = false
    @Published public var elapsedSeconds: Int = 0

    public var onStartClicked: (() -> Void)?
    public var onTogglePauseClicked: (() -> Void)?
    public var onStopFinishClicked: (() -> Void)?
    public var onCloseVideoBarClicked: (() -> Void)?

    public init() {}

    public func loadDefaults(from prefs: AppPreferences = .shared) {
        let cfg = prefs.config
        self.fps = cfg.recordingDefaultFPS
        self.showCursor = cfg.recordingShowCursor
        self.showClickHighlight = cfg.recordingShowClickHighlight
        self.captureSystemAudio = cfg.recordingCaptureSystemAudio
        self.captureMicrophone = cfg.recordingCaptureMicrophone
        self.elapsedSeconds = 0
        self.state = .ready
    }

    public var formattedDuration: String {
        let mins = elapsedSeconds / 60
        let secs = elapsedSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

/// Embedded secondary Video Recording Toolbar rendered directly underneath the primary Screenshot Toolbar
/// inside `SnipToolbarSwiftUIView` (zero page jump; primary screenshot & annotation tools remain live above!).
public struct EmbeddedVideoToolbarRow: View {
    @ObservedObject var hudVM: RecordingHUDViewModel
    public let hasActiveDrawingTool: Bool
    public let onSwitchToWindowInteraction: () -> Void

    @ObservedObject private var prefs = AppPreferences.shared

    public init(
        hudVM: RecordingHUDViewModel,
        hasActiveDrawingTool: Bool,
        onSwitchToWindowInteraction: @escaping () -> Void
    ) {
        self.hudVM = hudVM
        self.hasActiveDrawingTool = hasActiveDrawingTool
        self.onSwitchToWindowInteraction = onSwitchToWindowInteraction
    }

    public var body: some View {
        HStack(spacing: 8) {
            switch hudVM.state {
            case .idle, .ready:
                // [24 FPS ⌄] [🖱] [◎] [🔊] [🎙] | [● 开始录制]
                Menu {
                    ForEach([5, 15, 24, 30, 60], id: \.self) { rate in
                        Button {
                            hudVM.fps = rate
                        } label: {
                            HStack {
                                Text("\(rate) FPS")
                                if hudVM.fps == rate { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    Text("\(hudVM.fps) FPS")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.10)))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(tr("选择录制帧率", "Select recording frame rate"))

                toggleIconButton(
                    isOn: $hudVM.showCursor,
                    icon: "cursorarrow",
                    help: tr("显示鼠标指针", "Show mouse cursor")
                )
                toggleIconButton(
                    isOn: $hudVM.showClickHighlight,
                    icon: "target",
                    help: tr("记录鼠标点击波纹高亮", "Highlight mouse clicks")
                )
                toggleIconButton(
                    isOn: $hudVM.captureSystemAudio,
                    icon: "speaker.wave.2.fill",
                    help: tr("录制系统内部声音 (仅 MP4 保留音轨)", "Capture system audio (MP4 only)")
                )
                toggleIconButton(
                    isOn: $hudVM.captureMicrophone,
                    icon: "mic.fill",
                    help: tr("录制麦克风语音 (仅 MP4 保留音轨)", "Capture microphone audio (MP4 only)")
                )

                barDivider

                Button {
                    hudVM.onStartClicked?()
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 8.5, height: 8.5)
                        Text(tr("开始录制", "Record"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.red.opacity(0.30)))
                }
                .buttonStyle(.plain)
                .fixedSize()

                closeSubbarButton

            case .countdown(let sec):
                HStack(spacing: 8) {
                    Circle().fill(Color.orange).frame(width: 8.5, height: 8.5)
                    Text(tr("准备开始 \(sec)...", "Starting in \(sec)..."))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white)
                    closeSubbarButton
                }

            case .recording, .paused:
                let paused = (hudVM.state == .paused)
                HStack(spacing: 6) {
                    Circle()
                        .fill(paused ? Color.yellow : Color.red)
                        .frame(width: 8.5, height: 8.5)
                    Text(hudVM.formattedDuration)
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                        .frame(minWidth: 42)
                }

                barDivider

                // Live Draw vs Window Pass-Through status & one-click switcher
                if hasActiveDrawingTool {
                    Button {
                        onSwitchToWindowInteraction()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "hand.point.up.left.fill")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(tr("切回操作窗口", "Interact with Window"))
                                .font(.system(size: 11, weight: .medium))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .foregroundColor(Color(red: 0.35, green: 0.85, blue: 1.0))
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.cyan.opacity(0.16)))
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help(tr("当前正在画面上实时标注；点击或按 Esc 恢复穿透点击下方应用窗口", "Drawing live annotations; click or press Esc to interact with underlying app windows"))
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: "cursorarrow.click.2")
                            .font(.system(size: 10.5))
                        Text(tr("可操作窗口 · 点上方工具可实时标注", "Live Window · Pick tool above to draw"))
                            .font(.system(size: 11))
                    }
                    .foregroundColor(.white.opacity(0.68))
                    .fixedSize()
                }

                barDivider

                Button {
                    hudVM.onTogglePauseClicked?()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: paused ? "play.fill" : "pause.fill")
                            .font(.system(size: 10.5, weight: .bold))
                        Text(paused ? tr("继续", "Resume") : tr("暂停", "Pause"))
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .foregroundColor(.white)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .fixedSize()

                Button {
                    hudVM.onStopFinishClicked?()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10, weight: .bold))
                        Text(tr("完成", "Finish"))
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .foregroundColor(.white)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color(red: 0.12, green: 0.64, blue: 0.98)))
                }
                .buttonStyle(.plain)
                .fixedSize()

                closeSubbarButton

            case .finalizing:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).colorScheme(.dark)
                    Text(tr("正在生成预览...", "Generating preview..."))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.white.opacity(0.9))
                }
            }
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

    private func toggleIconButton(isOn: Binding<Bool>, icon: String, help: String) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 26, height: 26)
                .foregroundColor(isOn.wrappedValue ? Color(red: 0.22, green: 0.76, blue: 1.0) : .white.opacity(0.42))
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(isOn.wrappedValue ? Color.cyan.opacity(0.18) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var closeSubbarButton: some View {
        Button {
            hudVM.onCloseVideoBarClicked?()
        } label: {
            Image(systemName: "chevron.up")
                .font(.system(size: 11, weight: .bold))
                .frame(width: 22, height: 24)
                .foregroundColor(.white.opacity(0.68))
        }
        .buttonStyle(.plain)
        .help(tr("收起录屏工具栏并回到普通截图 (Esc)", "Collapse recording bar & return to normal snip (Esc)"))
    }

    private var barDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.22))
            .frame(width: 1, height: 15)
            .padding(.horizontal, 2)
    }
}

// MARK: - Embedded RecordingSessionController

@MainActor
public final class RecordingSessionController {
    public static let shared = RecordingSessionController()

    public let hudVM = RecordingHUDViewModel()
    public private(set) var regionGlobalRect: NSRect = .zero

    /// Invoked whenever `hudVM.state` changes so `SnipSessionController` can sync overlay pass-through & border color.
    public var onStateChanged: ((RecordingLifecycleState) -> Void)?
    /// Invoked right before launching `ScreenRecorderEngine` to collect the latest region & excluded toolbar window IDs.
    public var captureContextProvider: (() -> (region: NSRect, excludedWindowIDs: Set<Int>)?)?
    /// Invoked when the user clicks `完成` and the MP4 file is finalized.
    public var onRecordingCompleted: ((URL) -> Void)?
    /// Invoked when the user collapses/cancels the embedded video toolbar (`Esc` or `⌃`).
    public var onRequestCollapseVideoBar: (() -> Void)?

    private var engine: ScreenRecorderEngine?
    private let clickRipple = ClickRippleOverlayController()
    private var timerTask: Task<Void, Never>?
    private var countdownTask: Task<Void, Never>?

    private init() {
        setupHUDCallbacks()
    }

    public var isSessionOpen: Bool {
        hudVM.state != .idle
    }

    public var isActivelyCapturing: Bool {
        hudVM.state == .recording || hudVM.state == .paused
    }

    public func prepareEmbeddedSession(with targetGlobalRect: NSRect) {
        cancelSession(notifyCollapse: false)
        self.regionGlobalRect = targetGlobalRect.integral
        hudVM.loadDefaults(from: .shared)
        onStateChanged?(hudVM.state)
    }

    public func updateRegion(_ newRect: NSRect) {
        guard !isActivelyCapturing else { return }
        self.regionGlobalRect = newRect.integral
    }

    private func setupHUDCallbacks() {
        hudVM.onStartClicked = { [weak self] in
            self?.initiateStartWithOptionalCountdown()
        }
        hudVM.onTogglePauseClicked = { [weak self] in
            self?.togglePauseResume()
        }
        hudVM.onStopFinishClicked = { [weak self] in
            self?.stopAndPresentPreview()
        }
        hudVM.onCloseVideoBarClicked = { [weak self] in
            self?.cancelSession(notifyCollapse: true)
        }
    }

    private func initiateStartWithOptionalCountdown() {
        if let ctx = captureContextProvider?() {
            self.regionGlobalRect = ctx.region.integral
        }
        let countdown = max(0, AppPreferences.shared.config.recordingCountdownSeconds)
        if countdown == 0 {
            launchCaptureEngine()
            return
        }

        countdownTask?.cancel()
        countdownTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            for rem in stride(from: countdown, through: 1, by: -1) {
                self.hudVM.state = .countdown(remaining: rem)
                self.onStateChanged?(self.hudVM.state)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
            }
            self.launchCaptureEngine()
        }
    }

    private func launchCaptureEngine() {
        var excludedIDs = Set<Int>()
        if let ctx = captureContextProvider?() {
            self.regionGlobalRect = ctx.region.integral
            excludedIDs = ctx.excludedWindowIDs
        }

        let opts = RecordingCaptureOptions(
            fps: hudVM.fps,
            quality: AppPreferences.shared.config.recordingVideoQuality,
            showCursor: hudVM.showCursor,
            captureSystemAudio: hudVM.captureSystemAudio,
            captureMicrophone: hudVM.captureMicrophone
        )

        let rec = ScreenRecorderEngine()
        rec.onStreamError = { [weak self] err in
            GeckoLogger.shared.log("Recording stream stopped with error: \(err.localizedDescription)")
            self?.cancelSession(notifyCollapse: true)
        }
        self.engine = rec

        Task { @MainActor in
            do {
                try await rec.start(
                    regionGlobalAppKitRect: self.regionGlobalRect,
                    excludedWindowNumbers: excludedIDs,
                    options: opts
                )
                self.hudVM.elapsedSeconds = 0
                self.hudVM.state = .recording
                self.onStateChanged?(.recording)

                if self.hudVM.showClickHighlight {
                    self.clickRipple.isEnabled = true
                    self.clickRipple.isPaused = false
                    self.clickRipple.startMonitoring(in: self.regionGlobalRect)
                }

                self.startDurationTimer()
            } catch {
                self.cancelSession(notifyCollapse: true)
                let alert = NSAlert()
                alert.messageText = tr("无法启动屏幕录制", "Failed to Start Screen Recording")
                alert.informativeText = error.localizedDescription
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }

    private func startDurationTimer() {
        timerTask?.cancel()
        timerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self = self, !Task.isCancelled else { return }
                if self.hudVM.state == .recording {
                    self.hudVM.elapsedSeconds += 1
                }
            }
        }
    }

    public func togglePauseResume() {
        guard let rec = engine else { return }
        if hudVM.state == .recording {
            rec.setPaused(true)
            hudVM.state = .paused
            clickRipple.isPaused = true
            onStateChanged?(.paused)
        } else if hudVM.state == .paused {
            rec.setPaused(false)
            hudVM.state = .recording
            clickRipple.isPaused = false
            onStateChanged?(.recording)
        }
    }

    public func stopAndPresentPreview() {
        guard let rec = engine else {
            cancelSession(notifyCollapse: true)
            return
        }
        timerTask?.cancel()
        timerTask = nil
        clickRipple.stopMonitoring()
        hudVM.state = .finalizing
        onStateChanged?(.finalizing)
        self.engine = nil

        Task { @MainActor in
            do {
                let mp4URL = try await rec.stop()
                self.hudVM.state = .idle
                self.onStateChanged?(.idle)
                self.onRecordingCompleted?(mp4URL)
                RecordingPreviewWindowController.shared.present(sourceMP4URL: mp4URL)
            } catch {
                self.hudVM.state = .idle
                self.onStateChanged?(.idle)
                self.onRequestCollapseVideoBar?()
                let alert = NSAlert()
                alert.messageText = tr("录制结束处理失败", "Failed to Finalize Recording")
                alert.informativeText = error.localizedDescription
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }

    public func cancelSession(notifyCollapse: Bool = false) {
        countdownTask?.cancel()
        countdownTask = nil
        timerTask?.cancel()
        timerTask = nil
        clickRipple.stopMonitoring()

        if let rec = engine {
            engine = nil
            Task { await rec.discard() }
        }
        hudVM.state = .idle
        onStateChanged?(.idle)
        if notifyCollapse {
            onRequestCollapseVideoBar?()
        }
    }
}
