#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Renders Resources/icon.svg 1:1 verbatim (no extra background, border, or modification)
// into multi-resolution Resources/AppIcon.icns (16x16 through 1024x1024).

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func hexColor(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: sRGB, components: [r / 255.0, g / 255.0, b / 255.0, a])!
}

func fillSVGPolygon(_ points: [(CGFloat, CGFloat)], color: CGColor, in ctx: CGContext) {
    guard let first = points.first else { return }
    let path = CGMutablePath()
    path.move(to: CGPoint(x: first.0, y: first.1))
    for pt in points.dropFirst() {
        path.addLine(to: CGPoint(x: pt.0, y: pt.1))
    }
    path.closeSubpath()
    ctx.setFillColor(color)
    ctx.addPath(path)
    ctx.fillPath()
}

func renderIcon(pixelSize: Int) -> CGImage {
    let ctx = CGContext(
        data: nil,
        width: pixelSize,
        height: pixelSize,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    // Flip to SVG top-left (0, 0) -> (256, 256) coordinate system verbatim
    let scale = CGFloat(pixelSize) / 256.0
    ctx.translateBy(x: 0, y: CGFloat(pixelSize))
    ctx.scaleBy(x: scale, y: -scale)

    // 1. 蓝：左上方块 (#4f90ff)
    fillSVGPolygon(
        [(53.9, 47.5), (114.1, 47.5), (114.1, 113.7), (53.9, 113.7)],
        color: hexColor(0x4F, 0x90, 0xFF),
        in: ctx
    )
    // 2. 红：左下切角块 (#e84343)
    fillSVGPolygon(
        [(53.9, 124.9), (114.1, 124.9), (114.1, 162.7), (53.9, 222.9)],
        color: hexColor(0xE8, 0x43, 0x43),
        in: ctx
    )
    // 3. 绿：右下切角块 (#82c341)
    fillSVGPolygon(
        [(126.1, 124.9), (186.3, 124.9), (186.3, 222.9), (126.1, 162.7)],
        color: hexColor(0x82, 0xC3, 0x41),
        in: ctx
    )
    // 4. 黄色原位残影 (#ffc700, opacity 0.22)
    fillSVGPolygon(
        [(126.1, 47.5), (186.3, 47.5), (186.3, 113.7), (126.1, 113.7)],
        color: hexColor(0xFF, 0xC7, 0x00, 0.22),
        in: ctx
    )
    // 5. 悬浮阴影 (#1f2937, opacity 0.16)
    fillSVGPolygon(
        [(144.2, 38.9), (204.4, 38.9), (204.4, 105.1), (144.2, 105.1)],
        color: hexColor(0x1F, 0x29, 0x37, 0.16),
        in: ctx
    )
    // 6. 黄：抬起的方块 (#ffc700)
    fillSVGPolygon(
        [(139.9, 33.7), (200.1, 33.7), (200.1, 100.0), (139.9, 100.0)],
        color: hexColor(0xFF, 0xC7, 0x00),
        in: ctx
    )

    return ctx.makeImage()!
}

func savePNG(_ image: CGImage, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "GeckoIcon", code: 1)
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw NSError(domain: "GeckoIcon", code: 2)
    }
}

let rootDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let resourcesDir = rootDir.appendingPathComponent("Resources", isDirectory: true)
try FileManager.default.createDirectory(at: resourcesDir, withIntermediateDirectories: true)

// Remove old preview PNGs
try? FileManager.default.removeItem(at: resourcesDir.appendingPathComponent("gecko-icon-preview.png"))
try? FileManager.default.removeItem(at: resourcesDir.appendingPathComponent("menubar-icon-preview.png"))

let iconsetURL = FileManager.default.temporaryDirectory
    .appendingPathComponent("GeckoAppIcon_\(UUID().uuidString).iconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconsetURL) }

let sizes: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, px) in sizes {
    try savePNG(renderIcon(pixelSize: px), to: iconsetURL.appendingPathComponent(name))
}

let icnsURL = resourcesDir.appendingPathComponent("AppIcon.icns")
let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetURL.path, "-o", icnsURL.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else { exit(1) }
print("✅ Generated verbatim AppIcon.icns from icon.svg")
