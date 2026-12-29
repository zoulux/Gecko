import AppKit

public final class SnipOverlayWindow: NSWindow {
    public let snapshot: DisplaySnapshot

    public init(snapshot: DisplaySnapshot, canvasView: NSView) {
        self.snapshot = snapshot
        super.init(
            contentRect: snapshot.screenFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        self.isOpaque = false
        self.hasShadow = false
        self.backgroundColor = .clear
        // Sits above all apps, floating Pins, Dock, and Menu Bar, while remaining capturable by ScreenCaptureKit
        // so live annotations drawn on SnipCanvasView are recorded directly into the video!
        self.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 10)
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        self.acceptsMouseMovedEvents = true
        self.ignoresMouseEvents = false
        self.isReleasedWhenClosed = false
        self.contentView = canvasView
        self.setFrame(snapshot.screenFrame, display: true)
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { true }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // When typing inside the inline `[T]` text box, let AppKit's Edit menu handle ⌘A / ⌘C / ⌘V / ⌘X / ⌘Z!
        if let canvas = contentView as? SnipCanvasView, canvas.hasActiveTextEditor {
            return super.performKeyEquivalent(with: event)
        }
        // Otherwise route Command shortcuts (⌘Z, ⇧⌘Z, ⌘C, ⌘A, ⌘S, ⌘O) directly to SnipCanvasView!
        if event.type == .keyDown && event.modifierFlags.intersection([.command, .control]) != [] {
            contentView?.keyDown(with: event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
