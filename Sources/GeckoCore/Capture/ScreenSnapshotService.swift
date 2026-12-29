import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

public struct PixelRGB: Equatable, Sendable {
    public let r: UInt8
    public let g: UInt8
    public let b: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    public var hexString: String {
        String(format: "#%02X%02X%02X", r, g, b)
    }

    public var rgbString: String {
        "\(r), \(g), \(b)"
    }

    public var nsColor: NSColor {
        NSColor(
            srgbRed: CGFloat(r) / 255.0,
            green: CGFloat(g) / 255.0,
            blue: CGFloat(b) / 255.0,
            alpha: 1.0
        )
    }
}

public enum CoordinateConverter {
    public static var primaryScreenHeight: CGFloat {
        NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
            ?? NSScreen.screens.first?.frame.height
            ?? 900.0
    }

    public static func cgRectToAppKit(_ cgRect: CGRect, primaryHeight: CGFloat = primaryScreenHeight) -> NSRect {
        NSRect(
            x: cgRect.origin.x,
            y: primaryHeight - cgRect.origin.y - cgRect.height,
            width: cgRect.width,
            height: cgRect.height
        )
    }

    public static func appKitRectToCG(_ nsRect: NSRect, primaryHeight: CGFloat = primaryScreenHeight) -> CGRect {
        CGRect(
            x: nsRect.origin.x,
            y: primaryHeight - nsRect.origin.y - nsRect.height,
            width: nsRect.width,
            height: nsRect.height
        )
    }

    public static func appKitPointToCG(_ point: NSPoint, primaryHeight: CGFloat = primaryScreenHeight) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    public static func pixelCropRect(
        for globalAppKitRect: NSRect,
        in screenFrame: NSRect,
        imagePixelWidth: Int,
        imagePixelHeight: Int
    ) -> CGRect? {
        let intersection = globalAppKitRect.intersection(screenFrame)
        guard !intersection.isNull, intersection.width >= 1, intersection.height >= 1 else {
            return nil
        }

        let scaleX = CGFloat(imagePixelWidth) / screenFrame.width
        let scaleY = CGFloat(imagePixelHeight) / screenFrame.height

        let localX = intersection.minX - screenFrame.minX
        let localTopY = screenFrame.maxY - intersection.maxY

        let px = max(0, min(CGFloat(imagePixelWidth - 1), round(localX * scaleX)))
        let py = max(0, min(CGFloat(imagePixelHeight - 1), round(localTopY * scaleY)))
        let pw = max(1, min(CGFloat(imagePixelWidth) - px, round(intersection.width * scaleX)))
        let ph = max(1, min(CGFloat(imagePixelHeight) - py, round(intersection.height * scaleY)))

        return CGRect(x: px, y: py, width: pw, height: ph)
    }
}

/// Zero-full-screen-copy pixel sampler for the `15×15` magnifier loupe and `C` color picker.
/// Instead of allocating a `24~60 MB` full-screen `[UInt8]` RGBA copy on every snip, this sampler
/// maintains a single reusable `64×64` (`16 KB`) color-space-normalized sliding tile around the cursor.
public final class NormalizedPixelBuffer: @unchecked Sendable {
    public static let tileSide: Int = 64

    public let width: Int
    public let height: Int
    private let cgImage: CGImage
    private let targetSpace: CGColorSpace
    private let lock = NSLock()

    private var tileX: Int = -10_000
    private var tileY: Int = -10_000
    private var tileW: Int = 0
    private var tileH: Int = 0
    private var tileRGBA: [UInt8] = []

    public var allocatedTileByteCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return tileRGBA.count
    }

    public init(cgImage: CGImage, colorSpaceOption: MagnifierColorSpaceOption = .sRGB) {
        self.cgImage = cgImage
        self.width = cgImage.width
        self.height = cgImage.height

        switch colorSpaceOption {
        case .sRGB:
            self.targetSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        case .displayNative:
            self.targetSpace = cgImage.colorSpace
                ?? CGColorSpace(name: CGColorSpace.displayP3)
                ?? CGColorSpace(name: CGColorSpace.sRGB)
                ?? CGColorSpaceCreateDeviceRGB()
        }
    }

    public func pixelAt(x: Int, y: Int) -> PixelRGB {
        guard width > 0, height > 0 else { return PixelRGB(r: 0, g: 0, b: 0) }
        let clampedX = max(0, min(width - 1, x))
        let clampedY = max(0, min(height - 1, y))

        lock.lock()
        defer { lock.unlock() }

        if clampedX < tileX || clampedX >= tileX + tileW || clampedY < tileY || clampedY >= tileY + tileH {
            loadTile(centeredAroundX: clampedX, y: clampedY)
        }

        guard tileW > 0, tileH > 0, !tileRGBA.isEmpty else {
            return PixelRGB(r: 0, g: 0, b: 0)
        }

        let localX = clampedX - tileX
        let localY = clampedY - tileY
        let offset = (localY * Self.tileSide + localX) * 4
        return PixelRGB(
            r: tileRGBA[offset],
            g: tileRGBA[offset + 1],
            b: tileRGBA[offset + 2]
        )
    }

    private func loadTile(centeredAroundX cx: Int, y cy: Int) {
        let side = Self.tileSide
        let half = side / 2
        let tx = max(0, min(max(0, width - side), cx - half))
        let ty = max(0, min(max(0, height - side), cy - half))
        let tw = min(side, width - tx)
        let th = min(side, height - ty)
        guard tw > 0, th > 0 else { return }

        guard let subImage = cgImage.cropping(to: CGRect(x: tx, y: ty, width: tw, height: th)) else {
            return
        }

        if tileRGBA.count != side * side * 4 {
            tileRGBA = [UInt8](repeating: 0, count: side * side * 4)
        }

        tileRGBA.withUnsafeMutableBytes { rawPtr in
            if let baseAddress = rawPtr.baseAddress,
               let ctx = CGContext(
                   data: baseAddress,
                   width: tw,
                   height: th,
                   bitsPerComponent: 8,
                   bytesPerRow: side * 4,
                   space: targetSpace,
                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
               ) {
                ctx.interpolationQuality = .none
                ctx.draw(subImage, in: CGRect(x: 0, y: 0, width: tw, height: th))
            }
        }

        tileX = tx
        tileY = ty
        tileW = tw
        tileH = th
    }
}

public struct DisplaySnapshot {
    public let displayID: CGDirectDisplayID
    public let screenFrame: NSRect
    public let scaleFactor: CGFloat
    public let cgImage: CGImage
    public let pixelBuffer: NormalizedPixelBuffer

    public init(
        displayID: CGDirectDisplayID,
        screenFrame: NSRect,
        scaleFactor: CGFloat,
        cgImage: CGImage,
        colorSpaceOption: MagnifierColorSpaceOption = .sRGB
    ) {
        self.displayID = displayID
        self.screenFrame = screenFrame
        self.scaleFactor = scaleFactor
        self.cgImage = cgImage
        self.pixelBuffer = NormalizedPixelBuffer(cgImage: cgImage, colorSpaceOption: colorSpaceOption)
    }

    public func pixelCoordinates(for globalAppKitPoint: NSPoint) -> (x: Int, y: Int) {
        let scaleX = CGFloat(cgImage.width) / screenFrame.width
        let scaleY = CGFloat(cgImage.height) / screenFrame.height
        let px = Int(floor((globalAppKitPoint.x - screenFrame.minX) * scaleX))
        let py = Int(floor((screenFrame.maxY - globalAppKitPoint.y) * scaleY))
        return (
            max(0, min(max(0, cgImage.width - 1), px)),
            max(0, min(max(0, cgImage.height - 1), py))
        )
    }

    public func colorAt(globalAppKitPoint: NSPoint) -> PixelRGB {
        let (px, py) = pixelCoordinates(for: globalAppKitPoint)
        return pixelBuffer.pixelAt(x: px, y: py)
    }

    public func crop(globalAppKitRect: NSRect) -> CGImage? {
        guard let cropRect = CoordinateConverter.pixelCropRect(
            for: globalAppKitRect,
            in: screenFrame,
            imagePixelWidth: cgImage.width,
            imagePixelHeight: cgImage.height
        ) else {
            return nil
        }
        return cgImage.cropping(to: cropRect)
    }
}

public enum ScreenSnapshotError: LocalizedError {
    case permissionDenied
    case noDisplaysFound

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未获得 macOS「屏幕录制」权限，请在系统设置 → 隐私与安全性 → 屏幕录制中允许 Gecko。"
        case .noDisplaysFound:
            return "未找到可用的显示器内容。"
        }
    }
}

public enum ScreenSnapshotService {
    public static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .map { CGDirectDisplayID($0.uint32Value) }
    }

    public static func screenContaining(globalPoint: NSPoint) -> NSScreen? {
        NSScreen.screens.first(where: { $0.frame.contains(globalPoint) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    /// Captures ONLY the single display where the cursor (or target rect) currently resides,
    /// avoiding allocating full-screen Retina buffers and overlays for idle secondary monitors.
    @MainActor
    public static func captureDisplay(
        for targetScreen: NSScreen,
        excludingProcessID: pid_t? = nil,
        includedOwnWindowIDs: Set<CGWindowID> = [],
        prefs: AppPreferences = .shared
    ) async throws -> DisplaySnapshot {
        guard let targetID = displayID(for: targetScreen) else {
            throw ScreenSnapshotError.noDisplaysFound
        }

        let shareableContent: SCShareableContent
        do {
            shareableContent = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw ScreenSnapshotError.permissionDenied
        }

        guard let scDisplay = shareableContent.displays.first(where: { $0.displayID == targetID })
            ?? shareableContent.displays.first else {
            throw ScreenSnapshotError.noDisplaysFound
        }

        let frame = targetScreen.frame
        let scale = targetScreen.backingScaleFactor
        let pixelWidth = max(1, Int(round(frame.width * scale)))
        let pixelHeight = max(1, Int(round(frame.height * scale)))
        let shouldShowCursor = prefs.config.captureCursor && !prefs.config.completelyDisableCursor
        let colorSpaceOpt = prefs.config.magnifierColorSpace

        let excludedWindows: [SCWindow]
        if let pid = excludingProcessID {
            excludedWindows = shareableContent.windows.filter { win in
                win.owningApplication?.processID == pid && !includedOwnWindowIDs.contains(win.windowID)
            }
        } else {
            excludedWindows = []
        }

        let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)
        let config = SCStreamConfiguration()
        config.width = pixelWidth
        config.height = pixelHeight
        config.showsCursor = shouldShowCursor
        config.scalesToFit = false
        config.capturesAudio = false

        let cgImage = try await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: config
        )

        return DisplaySnapshot(
            displayID: scDisplay.displayID,
            screenFrame: frame,
            scaleFactor: scale,
            cgImage: cgImage,
            colorSpaceOption: colorSpaceOpt
        )
    }

    @MainActor
    public static func captureAllDisplays(
        excludingProcessID: pid_t? = nil,
        includedOwnWindowIDs: Set<CGWindowID> = [],
        prefs: AppPreferences = .shared
    ) async throws -> [DisplaySnapshot] {
        let screens = NSScreen.screens
        guard !screens.isEmpty else {
            throw ScreenSnapshotError.noDisplaysFound
        }
        var snapshots: [DisplaySnapshot] = []
        for screen in screens {
            if let snap = try? await captureDisplay(
                for: screen,
                excludingProcessID: excludingProcessID,
                includedOwnWindowIDs: includedOwnWindowIDs,
                prefs: prefs
            ) {
                snapshots.append(snap)
            }
        }
        if snapshots.isEmpty {
            throw ScreenSnapshotError.noDisplaysFound
        }
        return snapshots
    }
}
