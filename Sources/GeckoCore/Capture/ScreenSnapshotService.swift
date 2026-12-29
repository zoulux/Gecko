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

public final class NormalizedPixelBuffer: @unchecked Sendable {
    public let width: Int
    public let height: Int
    private let rgbaBytes: [UInt8]

    public init(cgImage: CGImage, colorSpaceOption: MagnifierColorSpaceOption = .sRGB) {
        let w = cgImage.width
        let h = cgImage.height
        self.width = w
        self.height = h

        let targetSpace: CGColorSpace? = {
            switch colorSpaceOption {
            case .sRGB:
                return CGColorSpace(name: CGColorSpace.sRGB)
            case .displayNative:
                return cgImage.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpace(name: CGColorSpace.sRGB)
            }
        }()

        var buffer = [UInt8](repeating: 0, count: max(1, w * h * 4))
        if w > 0, h > 0, let space = targetSpace {
            buffer.withUnsafeMutableBytes { rawPtr in
                if let baseAddress = rawPtr.baseAddress,
                   let ctx = CGContext(
                       data: baseAddress,
                       width: w,
                       height: h,
                       bitsPerComponent: 8,
                       bytesPerRow: w * 4,
                       space: space,
                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                   ) {
                    ctx.interpolationQuality = .none
                    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
                }
            }
        }
        self.rgbaBytes = buffer
    }

    public func pixelAt(x: Int, y: Int) -> PixelRGB {
        guard width > 0, height > 0 else { return PixelRGB(r: 0, g: 0, b: 0) }
        let clampedX = max(0, min(width - 1, x))
        let clampedY = max(0, min(height - 1, y))
        let offset = (clampedY * width + clampedX) * 4
        return PixelRGB(
            r: rgbaBytes[offset],
            g: rgbaBytes[offset + 1],
            b: rgbaBytes[offset + 2]
        )
    }
}

public struct DisplaySnapshot {
    public let displayID: CGDirectDisplayID
    public let screenFrame: NSRect
    public let scaleFactor: CGFloat
    public let cgImage: CGImage
    public let nsImage: NSImage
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
        self.nsImage = NSImage(cgImage: cgImage, size: screenFrame.size)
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

        let shareableContent: SCShareableContent
        do {
            shareableContent = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw ScreenSnapshotError.permissionDenied
        }

        struct ScreenTarget: Sendable {
            let displayID: CGDirectDisplayID
            let frame: NSRect
            let scale: CGFloat
            let pixelWidth: Int
            let pixelHeight: Int
        }

        let targets: [ScreenTarget] = screens.compactMap { screen in
            guard let idNum = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return nil
            }
            let scale = screen.backingScaleFactor
            return ScreenTarget(
                displayID: CGDirectDisplayID(idNum.uint32Value),
                frame: screen.frame,
                scale: scale,
                pixelWidth: max(1, Int(round(screen.frame.width * scale))),
                pixelHeight: max(1, Int(round(screen.frame.height * scale)))
            )
        }

        let shouldShowCursor = prefs.config.captureCursor && !prefs.config.completelyDisableCursor
        let colorSpaceOpt = prefs.config.magnifierColorSpace

        var snapshots: [DisplaySnapshot] = []
        for target in targets {
            guard let scDisplay = shareableContent.displays.first(where: { $0.displayID == target.displayID }) else {
                continue
            }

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
            config.width = target.pixelWidth
            config.height = target.pixelHeight
            config.showsCursor = shouldShowCursor
            config.scalesToFit = false
            config.capturesAudio = false

            let cgImage = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )

            snapshots.append(
                DisplaySnapshot(
                    displayID: target.displayID,
                    screenFrame: target.frame,
                    scaleFactor: target.scale,
                    cgImage: cgImage,
                    colorSpaceOption: colorSpaceOpt
                )
            )
        }

        if snapshots.isEmpty {
            throw ScreenSnapshotError.noDisplaysFound
        }
        return snapshots
    }
}
