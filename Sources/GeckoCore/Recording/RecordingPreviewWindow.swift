import AppKit
import AVFoundation
import AVKit
import SwiftUI
import UniformTypeIdentifiers

struct EmbeddedAVPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = player
        view.showsFullScreenToggleButton = false
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}

@MainActor
public final class RecordingPreviewViewModel: ObservableObject {
    public let sourceMP4URL: URL
    public let player: AVPlayer

    @Published public var durationSeconds: Double = 1.0
    @Published public var pixelSize: CGSize = CGSize(width: 640, height: 480)
    @Published public var sourceFileSizeBytes: Int64 = 0

    @Published public var trimStart: Double = 0.0
    @Published public var trimEnd: Double = 1.0

    @Published public var selectedFormat: RecordingExportFormat
    @Published public var gifFPS: Int
    @Published public var gifScalePercent: Int
    @Published public var gifShowProgressBar: Bool

    @Published public var isExporting: Bool = false
    @Published public var exportProgress: Double = 0.0
    @Published public var statusNotice: String?

    private let prefs = AppPreferences.shared

    public init(sourceMP4URL: URL) {
        self.sourceMP4URL = sourceMP4URL
        self.player = AVPlayer(url: sourceMP4URL)

        let cfg = prefs.config
        self.selectedFormat = cfg.recordingDefaultExportFormat
        self.gifFPS = cfg.recordingGIFDefaultFPS
        self.gifScalePercent = cfg.recordingGIFScalePercent
        self.gifShowProgressBar = cfg.recordingGIFShowProgressBar

        Task { @MainActor in
            if let meta = try? await RecordingExporter.inspectVideo(at: sourceMP4URL) {
                self.durationSeconds = meta.durationSeconds
                self.trimEnd = meta.durationSeconds
                self.pixelSize = meta.pixelSize
                self.sourceFileSizeBytes = meta.fileSizeBytes
            }
            self.player.play()
        }
    }

    public var trimmedDuration: Double {
        max(0.1, trimEnd - trimStart)
    }

    public var scaledGIFSizeText: String {
        let ratio = CGFloat(gifScalePercent) / 100.0
        let w = Int(round(pixelSize.width * ratio))
        let h = Int(round(pixelSize.height * ratio))
        return "\(w) × \(h) px"
    }

    public func seekPreview(to seconds: Double) {
        let cm = CMTime(seconds: max(0, min(durationSeconds, seconds)), preferredTimescale: 600)
        player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    public func exportToSavePanel() {
        let ext = selectedFormat.rawValue
        let baseName = (OutputNaming.expandPattern(prefs.config.manualSavePattern) as NSString).deletingPathExtension
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(baseName).\(ext)"
        panel.allowedContentTypes = (selectedFormat == .gif) ? [.gif] : [.mpeg4Movie]
        panel.canCreateDirectories = true

        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let destURL = panel.url else { return }
        runExport(to: destURL) { [weak self] url in
            self?.showNotice(tr("✓ 已保存 \(url.lastPathComponent)", "✓ Saved \(url.lastPathComponent)"))
        }
    }

    public func quickSave() {
        let ext = selectedFormat.rawValue
        let expanded = (OutputNaming.expandPattern(prefs.config.quickSavePathPattern) as NSString).expandingTildeInPath
        let baseNoExt = (expanded as NSString).deletingPathExtension
        let destURL = URL(fileURLWithPath: "\(baseNoExt).\(ext)")
        runExport(to: destURL) { [weak self] url in
            self?.showNotice(tr("✓ 已快捷保存至 \(url.lastPathComponent)", "✓ Quick saved \(url.lastPathComponent)"))
            if self?.prefs.config.quickSaveShowNotification == true {
                OutputNaming.postSaveNotificationIfNeeded(url: url)
            }
        }
    }

    public func copyToClipboard() {
        let ext = selectedFormat.rawValue
        let tempDest = FileManager.default.temporaryDirectory
            .appendingPathComponent("Gecko_\(Int(Date().timeIntervalSince1970)).\(ext)")
        runExport(to: tempDest) { [weak self] url in
            let pb = NSPasteboard.general
            pb.clearContents()
            if self?.selectedFormat == .gif, let gifData = try? Data(contentsOf: url) {
                pb.setData(gifData, forType: NSPasteboard.PasteboardType(UTType.gif.identifier))
                pb.writeObjects([url as NSURL])
            } else {
                pb.writeObjects([url as NSURL])
            }
            self?.showNotice(tr("✓ 已复制 \(ext.uppercased()) 到剪贴板", "✓ Copied \(ext.uppercased()) to clipboard"))
        }
    }

    private func runExport(to destinationURL: URL, onSuccess: @escaping (URL) -> Void) {
        guard !isExporting else { return }
        player.pause()
        isExporting = true
        exportProgress = 0.05
        statusNotice = nil

        let src = sourceMP4URL
        let total = durationSeconds
        let start = trimStart
        let end = trimEnd
        let fmt = selectedFormat
        let fps = gifFPS
        let scale = gifScalePercent
        let bar = gifShowProgressBar

        Task { @MainActor in
            do {
                switch fmt {
                case .mp4:
                    try await RecordingExporter.exportMP4(
                        sourceURL: src,
                        totalDuration: total,
                        trimStart: start,
                        trimEnd: end,
                        destinationURL: destinationURL
                    )
                    self.exportProgress = 1.0
                case .gif:
                    try await RecordingExporter.exportGIF(
                        sourceURL: src,
                        totalDuration: total,
                        trimStart: start,
                        trimEnd: end,
                        fps: fps,
                        scalePercent: scale,
                        showProgressBar: bar,
                        destinationURL: destinationURL
                    ) { prog in
                        Task { @MainActor in
                            self.exportProgress = prog
                        }
                    }
                }
                self.isExporting = false
                onSuccess(destinationURL)
            } catch {
                self.isExporting = false
                self.showNotice(tr("导出失败: \(error.localizedDescription)", "Export failed: \(error.localizedDescription)"))
            }
        }
    }

    public func cleanupTempRecording() {
        player.pause()
        try? FileManager.default.removeItem(at: sourceMP4URL)
    }

    private func showNotice(_ text: String) {
        statusNotice = text
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if self.statusNotice == text {
                self.statusNotice = nil
            }
        }
    }
}

struct RecordingPreviewSwiftUIView: View {
    @ObservedObject var vm: RecordingPreviewViewModel
    @ObservedObject private var prefs = AppPreferences.shared

    var body: some View {
        VStack(spacing: 0) {
            // 1. Video Playback Preview Stage
            EmbeddedAVPlayerView(player: vm.player)
                .frame(minHeight: 310)
                .background(Color.black)

            Divider()

            // 2. Trim & Conditional Format Settings Panel
            VStack(alignment: .leading, spacing: 11) {
                // Trim Range Row
                HStack(spacing: 10) {
                    Text(tr("片段裁剪:", "Trim:"))
                        .font(.system(size: 12.5, weight: .medium))
                        .frame(width: 68, alignment: .trailing)

                    Text(tr("起点 \(String(format: "%.1fs", vm.trimStart))", "Start \(String(format: "%.1fs", vm.trimStart))"))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(.secondary)
                    Slider(
                        value: Binding(
                            get: { vm.trimStart },
                            set: {
                                vm.trimStart = min($0, max(0, vm.trimEnd - 0.2))
                                vm.seekPreview(to: vm.trimStart)
                            }
                        ),
                        in: 0...max(0.2, vm.durationSeconds)
                    )

                    Text(tr("终点 \(String(format: "%.1fs", vm.trimEnd))", "End \(String(format: "%.1fs", vm.trimEnd))"))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(.secondary)
                    Slider(
                        value: Binding(
                            get: { vm.trimEnd },
                            set: {
                                vm.trimEnd = max($0, min(vm.durationSeconds, vm.trimStart + 0.2))
                                vm.seekPreview(to: vm.trimEnd)
                            }
                        ),
                        in: 0...max(0.2, vm.durationSeconds)
                    )

                    Text(tr("共 \(String(format: "%.1fs", vm.trimmedDuration))", "Total \(String(format: "%.1fs", vm.trimmedDuration))"))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .frame(width: 78, alignment: .trailing)
                }

                // Format Switcher Row
                HStack(spacing: 12) {
                    Text(tr("导出格式:", "Format:"))
                        .font(.system(size: 12.5, weight: .medium))
                        .frame(width: 68, alignment: .trailing)

                    Picker("", selection: $vm.selectedFormat) {
                        ForEach(RecordingExportFormat.allCases, id: \.self) { fmt in
                            Text(fmt.displayName).tag(fmt)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 230)
                    .labelsHidden()

                    if vm.selectedFormat == .mp4 {
                        Text(tr("硬件 H.264 编码 · \(Int(vm.pixelSize.width)) × \(Int(vm.pixelSize.height)) px", "H.264 HW · \(Int(vm.pixelSize.width)) × \(Int(vm.pixelSize.height)) px"))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(.secondary)
                    } else {
                        Text(tr("输出尺寸: \(vm.scaledGIFSizeText)", "Output size: \(vm.scaledGIFSizeText)"))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                }

                // Conditional GIF Options (shown ONLY when GIF is selected!)
                if vm.selectedFormat == .gif {
                    HStack(spacing: 16) {
                        Spacer().frame(width: 56)
                        HStack(spacing: 6) {
                            Text(tr("帧率:", "FPS:"))
                                .font(.system(size: 12))
                            Picker("", selection: $vm.gifFPS) {
                                Text("10 FPS").tag(10)
                                Text("15 FPS").tag(15)
                                Text("24 FPS").tag(24)
                            }
                            .labelsHidden()
                            .frame(width: 90)
                        }

                        HStack(spacing: 6) {
                            Text(tr("缩放:", "Scale:"))
                                .font(.system(size: 12))
                            Picker("", selection: $vm.gifScalePercent) {
                                Text("100%").tag(100)
                                Text("75%").tag(75)
                                Text("50%").tag(50)
                            }
                            .labelsHidden()
                            .frame(width: 82)
                        }

                        Toggle(tr("叠加底部播放进度条", "Show bottom progress bar"), isOn: $vm.gifShowProgressBar)
                            .font(.system(size: 12))
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color(NSColor.windowBackgroundColor))

            Divider()

            // 3. Bottom Action Bar
            HStack(spacing: 10) {
                if vm.isExporting {
                    ProgressView(value: vm.exportProgress)
                        .frame(width: 140)
                    Text(tr("正在导出 \(Int(vm.exportProgress * 100))%...", "Exporting \(Int(vm.exportProgress * 100))%..."))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                } else if let notice = vm.statusNotice {
                    Text(notice)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.accentColor)
                }

                Spacer()

                Button {
                    vm.copyToClipboard()
                } label: {
                    Label(tr("复制到剪贴板", "Copy to Clipboard"), systemImage: "doc.on.doc")
                }
                .disabled(vm.isExporting)

                Button {
                    vm.quickSave()
                } label: {
                    Label(tr("快捷保存", "Quick Save"), systemImage: "bolt.fill")
                }
                .disabled(vm.isExporting)

                Button {
                    vm.exportToSavePanel()
                } label: {
                    Label(tr("另存为 \(vm.selectedFormat.rawValue.uppercased())...", "Save as \(vm.selectedFormat.rawValue.uppercased())..."), systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.borderedProminent)
                .disabled(vm.isExporting)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .background(Color(NSColor.windowBackgroundColor))
        }
        .frame(minWidth: 620, minHeight: 490)
    }
}

@MainActor
public final class RecordingPreviewWindowController: NSObject, NSWindowDelegate {
    public static let shared = RecordingPreviewWindowController()

    private var window: NSWindow?
    private var currentVM: RecordingPreviewViewModel?

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(
            forName: .geckoLanguageDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.window?.title = tr("Gecko 录屏回放与导出 (MP4 / GIF)", "Gecko Recording Preview & Export (MP4 / GIF)")
            }
        }
    }

    public func present(sourceMP4URL: URL) {
        currentVM?.cleanupTempRecording()
        window?.close()

        let vm = RecordingPreviewViewModel(sourceMP4URL: sourceMP4URL)
        self.currentVM = vm

        let hosting = NSHostingView(rootView: RecordingPreviewSwiftUIView(vm: vm))
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 520),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = tr("Gecko 录屏回放与导出 (MP4 / GIF)", "Gecko Recording Preview & Export (MP4 / GIF)")
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()
        win.contentView = hosting
        self.window = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    public func windowWillClose(_ notification: Notification) {
        currentVM?.cleanupTempRecording()
        currentVM = nil
    }
}
