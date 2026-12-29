import AppKit
import Foundation

/// Displays a sleek click-through expanding ripple ring at the cursor whenever the user clicks
/// inside the recording region (captured naturally into the recording stream when enabled!).
@MainActor
public final class ClickRippleOverlayController {
    private var globalMonitor: Any?
    public var activeRegion: NSRect = .zero
    public var isEnabled: Bool = true
    public var isPaused: Bool = false

    public init() {}

    public func startMonitoring(in region: NSRect) {
        stopMonitoring()
        self.activeRegion = region
        self.globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            let loc = NSEvent.mouseLocation
            let isRight = (event.type == .rightMouseDown)
            Task { @MainActor [weak self] in
                guard let self = self, self.isEnabled, !self.isPaused else { return }
                guard self.activeRegion.contains(loc) else { return }
                self.spawnRipple(at: loc, isRightClick: isRight)
            }
        }
    }

    public func stopMonitoring() {
        if let monitor = globalMonitor {
            NSEvent.removeMonitor(monitor)
            globalMonitor = nil
        }
    }

    private func spawnRipple(at globalPoint: NSPoint, isRightClick: Bool) {
        let size: CGFloat = 54
        let rect = NSRect(x: globalPoint.x - size * 0.5, y: globalPoint.y - size * 0.5, width: size, height: size)
        let win = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.ignoresMouseEvents = true
        win.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 8)
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        win.isReleasedWhenClosed = false

        let rippleView = ClickRippleAnimView(
            frame: NSRect(origin: .zero, size: rect.size),
            color: isRightClick ? NSColor.systemOrange : NSColor(srgbRed: 0.10, green: 0.68, blue: 1.0, alpha: 1.0)
        )
        win.contentView = rippleView
        win.orderFrontRegardless()

        rippleView.animate {
            win.orderOut(nil)
            win.close()
        }
    }
}

private final class ClickRippleAnimView: NSView {
    private let ringColor: NSColor
    private var progress: CGFloat = 0.0

    init(frame: NSRect, color: NSColor) {
        self.ringColor = color
        super.init(frame: frame)
        self.wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func animate(completion: @escaping () -> Void) {
        let steps = 12
        Task { @MainActor in
            for i in 1...steps {
                self.progress = CGFloat(i) / CGFloat(steps)
                self.needsDisplay = true
                try? await Task.sleep(nanoseconds: 22_000_000)
            }
            completion()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let minR: CGFloat = 5.0
        let maxR: CGFloat = bounds.width * 0.44
        let currentR = minR + (maxR - minR) * progress
        let alpha = max(0.0, (1.0 - progress) * 0.90)

        let ringRect = CGRect(
            x: bounds.midX - currentR,
            y: bounds.midY - currentR,
            width: currentR * 2,
            height: currentR * 2
        )
        ctx.setStrokeColor(ringColor.withAlphaComponent(alpha).cgColor)
        ctx.setLineWidth(2.6)
        ctx.strokeEllipse(in: ringRect)
    }
}
