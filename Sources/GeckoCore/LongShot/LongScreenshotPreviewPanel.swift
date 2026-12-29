import AppKit
import Carbon
import SwiftUI

@MainActor
public final class LongShotPreviewViewModel: ObservableObject {
    @Published public var previewCGImage: CGImage?
    @Published public var direction: LongShotDirection = .vertical
    @Published public var pixelWidth: Int = 0
    @Published public var pixelHeight: Int = 0
    @Published public var frameCount: Int = 0
    @Published public var isAutoScrolling: Bool = false
    @Published public var autoScrollSpeed: Int = 2 // 1: 慢, 2: 中, 3: 快
    @Published public var statusHint: String = ""
    @Published public var trimStartRatio: Double = 0.0
    @Published public var trimEndRatio: Double = 1.0
    @Published public var showTrimSliders: Bool = false

    public var onToggleDirection: ((LongShotDirection) -> Void)?
    public var onToggleAutoScroll: (() -> Void)?
    public var onResetStitching: (() -> Void)?
    public var onTrimChanged: (() -> Void)?
    public var onPinLongImage: (() -> Void)?
    public var onSaveLongImage: (() -> Void)?
    public var onCopyLongImage: (() -> Void)?
    public var onCloseLongShot: (() -> Void)?

    public init() {}

    public var dimensionsBadge: String {
        guard pixelWidth > 0, pixelHeight > 0 else { return "0 × 0 px" }
        return tr(
            "\(pixelWidth) × \(pixelHeight) px · \(frameCount)帧",
            "\(pixelWidth) × \(pixelHeight) px · \(frameCount)f"
        )
    }

    public func nudgeTrimStart(delta: Double) {
        showTrimSliders = true
        trimStartRatio = max(0.0, min(trimEndRatio - 0.05, trimStartRatio + delta))
        onTrimChanged?()
    }

    public func nudgeTrimEnd(delta: Double) {
        showTrimSliders = true
        trimEndRatio = min(1.0, max(trimStartRatio + 0.05, trimEndRatio + delta))
        onTrimChanged?()
    }
}

struct LongShotPreviewCardView: View {
    @ObservedObject var vm: LongShotPreviewViewModel
    @ObservedObject private var prefs = AppPreferences.shared

    private let cardBg = Color(red: 0.125, green: 0.135, blue: 0.16).opacity(0.96)
    private let wellBg = Color(red: 0.072, green: 0.078, blue: 0.095).opacity(0.90)
    private let accentGreen = Color(red: 0.16, green: 0.78, blue: 0.44)

    var body: some View {
        VStack(spacing: 0) {
            // 1. Header
            HStack(spacing: 6) {
                Circle()
                    .fill(vm.isAutoScrolling ? accentGreen : Color.cyan)
                    .frame(width: 7.5, height: 7.5)
                Text(tr("长截图预览", "Long Screenshot"))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.white.opacity(0.93))

                Spacer()

                Text(vm.dimensionsBadge)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.58))
                    .lineLimit(1)

                Button {
                    vm.onCloseLongShot?()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(.white.opacity(0.65))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help(tr("收起长截图 (Esc)", "Close Long Screenshot (Esc)"))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)

            // 2. Status Banner
            if !vm.statusHint.isEmpty {
                HStack(spacing: 5) {
                    Text(vm.statusHint)
                        .font(.system(size: 11))
                        .foregroundColor(Color(red: 0.55, green: 0.90, blue: 0.70))
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 5)
            }

            // 3. Scrollable Live Stitched Thumbnail Stage
            GeometryReader { geo in
                ScrollViewReader { proxy in
                    ScrollView(vm.direction == .vertical ? .vertical : .horizontal, showsIndicators: true) {
                        if let cg = vm.previewCGImage {
                            let nsImg = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                            if vm.direction == .vertical {
                                VStack(spacing: 0) {
                                    Image(nsImage: nsImg)
                                        .resizable()
                                        .interpolation(.high)
                                        .aspectRatio(CGFloat(max(1, cg.width)) / CGFloat(max(1, cg.height)), contentMode: .fit)
                                        .frame(maxWidth: max(120, geo.size.width - 14))
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                        .padding(6)
                                    Color.clear.frame(height: 1).id("stitch_tail")
                                }
                            } else {
                                HStack(spacing: 0) {
                                    Image(nsImage: nsImg)
                                        .resizable()
                                        .interpolation(.high)
                                        .aspectRatio(CGFloat(max(1, cg.width)) / CGFloat(max(1, cg.height)), contentMode: .fit)
                                        .frame(maxHeight: max(120, geo.size.height - 14))
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                        .padding(6)
                                    Color.clear.frame(width: 1).id("stitch_tail")
                                }
                            }
                        } else {
                            VStack(spacing: 8) {
                                ProgressView().controlSize(.small).colorScheme(.dark)
                                Text(tr("正在采集首帧...", "Capturing initial frame..."))
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.white.opacity(0.55))
                            }
                            .frame(width: geo.size.width, height: geo.size.height)
                        }
                    }
                    .onChange(of: vm.frameCount) {
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo("stitch_tail", anchor: .bottomTrailing)
                        }
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(wellBg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .stroke(Color.white.opacity(0.09), lineWidth: 1)
                    )
            )
            .padding(.horizontal, 10)

            // 4. Optional Start / End Trim Controls (PixPin J/K 首尾裁剪)
            if vm.showTrimSliders {
                VStack(spacing: 5) {
                    HStack(spacing: 6) {
                        Text(tr("裁开头(J):", "Trim Start(J):"))
                            .font(.system(size: 10.5))
                            .foregroundColor(.white.opacity(0.70))
                            .frame(width: 66, alignment: .trailing)
                        Slider(
                            value: Binding(
                                get: { vm.trimStartRatio },
                                set: {
                                    vm.trimStartRatio = min($0, max(0.0, vm.trimEndRatio - 0.05))
                                    vm.onTrimChanged?()
                                }
                            ),
                            in: 0.0...0.90
                        )
                        .controlSize(.mini)
                    }
                    HStack(spacing: 6) {
                        Text(tr("裁结尾(K):", "Trim End(K):"))
                            .font(.system(size: 10.5))
                            .foregroundColor(.white.opacity(0.70))
                            .frame(width: 66, alignment: .trailing)
                        Slider(
                            value: Binding(
                                get: { vm.trimEndRatio },
                                set: {
                                    vm.trimEndRatio = max($0, min(1.0, vm.trimStartRatio + 0.05))
                                    vm.onTrimChanged?()
                                }
                            ),
                            in: 0.10...1.0
                        )
                        .controlSize(.mini)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 7)
            }

            // 5. Bottom Action Bar
            HStack(spacing: 6) {
                Button {
                    vm.showTrimSliders.toggle()
                    if !vm.showTrimSliders && (vm.trimStartRatio > 0.001 || vm.trimEndRatio < 0.999) {
                        vm.trimStartRatio = 0.0
                        vm.trimEndRatio = 1.0
                        vm.onTrimChanged?()
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "crop")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(tr("裁剪", "Trim"))
                            .font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .foregroundColor(vm.showTrimSliders ? accentGreen : .white.opacity(0.84))
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(vm.showTrimSliders ? 0.16 : 0.09)))
                }
                .buttonStyle(.plain)
                .help(tr("裁剪长图首尾多余部分 (快捷键 J / K)", "Trim start/end overflow (Shortcuts J / K)"))

                Spacer()

                smallActionBtn(icon: "pin.fill", title: tr("贴图", "Pin")) {
                    vm.onPinLongImage?()
                }
                smallActionBtn(icon: "square.and.arrow.down", title: tr("保存", "Save")) {
                    vm.onSaveLongImage?()
                }

                Button {
                    vm.onCopyLongImage?()
                } label: {
                    Text(tr("复制", "Copy"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4.5)
                        .foregroundColor(.white)
                        .background(RoundedRectangle(cornerRadius: 5).fill(accentGreen))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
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

    private func smallActionBtn(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .medium))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .foregroundColor(.white.opacity(0.88))
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.10)))
        }
        .buttonStyle(.plain)
    }
}

@MainActor
public final class LongScreenshotPreviewPanelController {
    public static let shared = LongScreenshotPreviewPanelController()

    private var panel: NSPanel?

    private init() {}

    public func present(viewModel: LongShotPreviewViewModel, alongside selectionGlobalRect: NSRect) {
        let targetFrame = computeDockedFrame(anchorRect: selectionGlobalRect, preferredSize: panel?.frame.size)
        if let existing = panel {
            existing.contentView = NSHostingView(rootView: LongShotPreviewCardView(vm: viewModel))
            existing.setFrame(targetFrame, display: true)
            existing.orderFrontRegardless()
            return
        }

        let p = NSPanel(
            contentRect: targetFrame,
            styleMask: [.borderless, .nonactivatingPanel, .resizable],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.minSize = NSSize(width: 250, height: 280)
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 14)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.isReleasedWhenClosed = false
        p.contentView = NSHostingView(rootView: LongShotPreviewCardView(vm: viewModel))
        p.orderFrontRegardless()
        self.panel = p
    }

    public func reposition(alongside selectionGlobalRect: NSRect) {
        guard let p = panel, p.isVisible else { return }
        p.setFrame(computeDockedFrame(anchorRect: selectionGlobalRect, preferredSize: p.frame.size), display: true)
    }

    public func dismiss() {
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
    }

    private func computeDockedFrame(anchorRect: NSRect, preferredSize: NSSize?) -> NSRect {
        let gap: CGFloat = 14.0
        let width: CGFloat = preferredSize?.width ?? 285.0
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: anchorRect.midX, y: anchorRect.midY)) })
            ?? NSScreen.main
        let vFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let height: CGFloat = preferredSize?.height ?? min(max(330.0, anchorRect.height), vFrame.height - 80.0)

        let rightCandidateX = anchorRect.maxX + gap
        let leftCandidateX = anchorRect.minX - gap - width
        let x: CGFloat
        if rightCandidateX + width <= vFrame.maxX - 6 {
            x = rightCandidateX
        } else if leftCandidateX >= vFrame.minX + 6 {
            x = leftCandidateX
        } else {
            x = max(vFrame.minX + 8, vFrame.maxX - width - 10)
        }

        var y = anchorRect.maxY - height
        y = max(vFrame.minY + 8, min(vFrame.maxY - height - 8, y))
        return NSRect(x: round(x), y: round(y), width: round(width), height: round(height))
    }
}
