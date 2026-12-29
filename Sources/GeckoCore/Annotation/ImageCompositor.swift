import AppKit
import CoreGraphics
import CoreImage
import Foundation

public enum ImageCompositor {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Renders `baseCGImage` + chronological annotation & path-eraser layer at full Retina pixel resolution.
    /// Using `beginTransparencyLayer` ensures `.eraser` strokes (`blendMode = .clear`) only erase
    /// previously drawn annotations/mosaics along the brush path, cleanly revealing `baseCGImage` underneath!
    public static func renderComposite(
        baseCGImage: CGImage,
        logicalSize: NSSize,
        annotations: [AnnotationItem]
    ) -> CGImage {
        let pixelW = max(1, baseCGImage.width)
        let pixelH = max(1, baseCGImage.height)

        guard !annotations.isEmpty else {
            return baseCGImage
        }

        let colorSpace = baseCGImage.colorSpace
            ?? CGColorSpace(name: CGColorSpace.sRGB)
            ?? CGColorSpaceCreateDeviceRGB()

        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return baseCGImage
        }

        let fullPixelRect = CGRect(x: 0, y: 0, width: pixelW, height: pixelH)
        ctx.interpolationQuality = .high
        ctx.draw(baseCGImage, in: fullPixelRect)

        let scaleX = CGFloat(pixelW) / max(1.0, logicalSize.width)
        let scaleY = CGFloat(pixelH) / max(1.0, logicalSize.height)

        var cachedPixelated: CGImage?
        var cachedBlurred: CGImage?

        // Isolated transparency layer for all annotations + path erasers
        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)

        for item in annotations {
            if item.tool == .mosaic {
                let filteredImage: CGImage?
                switch item.style.mosaicEffect {
                case .pixelate:
                    if cachedPixelated == nil {
                        cachedPixelated = makePixelatedImage(
                            from: baseCGImage,
                            pixelScale: max(10.0, item.style.mosaicIntensity * scaleX)
                        )
                    }
                    filteredImage = cachedPixelated
                case .gaussianBlur:
                    if cachedBlurred == nil {
                        cachedBlurred = makeBlurredImage(
                            from: baseCGImage,
                            radius: max(8.0, item.style.mosaicIntensity * 0.9 * scaleX)
                        )
                    }
                    filteredImage = cachedBlurred
                }

                if let effectImg = filteredImage {
                    ctx.saveGState()
                    ctx.scaleBy(x: scaleX, y: scaleY)
                    AnnotationRenderer.addMosaicClipPath(for: item, in: ctx)
                    ctx.clip()
                    ctx.scaleBy(x: 1.0 / scaleX, y: 1.0 / scaleY)
                    ctx.interpolationQuality = .none
                    ctx.draw(effectImg, in: fullPixelRect)
                    ctx.restoreGState()
                }
            } else {
                ctx.saveGState()
                ctx.scaleBy(x: scaleX, y: scaleY)
                AnnotationRenderer.drawVectorItem(item, in: ctx, isSelected: false)
                ctx.restoreGState()
            }
        }

        ctx.endTransparencyLayer()
        ctx.restoreGState()

        return ctx.makeImage() ?? baseCGImage
    }

    public static func makePixelatedImage(from cgImage: CGImage, pixelScale: CGFloat) -> CGImage? {
        let extent = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        let ciInput = CIImage(cgImage: cgImage).clampedToExtent()
        guard let filter = CIFilter(name: "CIPixellate") else { return nil }
        filter.setValue(ciInput, forKey: kCIInputImageKey)
        filter.setValue(max(6.0, pixelScale), forKey: kCIInputScaleKey)
        filter.setValue(CIVector(x: extent.midX, y: extent.midY), forKey: kCIInputCenterKey)
        guard let output = filter.outputImage?.cropped(to: extent) else { return nil }
        return ciContext.createCGImage(output, from: extent)
    }

    public static func makeBlurredImage(from cgImage: CGImage, radius: CGFloat) -> CGImage? {
        let extent = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
        let ciInput = CIImage(cgImage: cgImage).clampedToExtent()
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(ciInput, forKey: kCIInputImageKey)
        filter.setValue(max(4.0, radius), forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: extent) else { return nil }
        return ciContext.createCGImage(output, from: extent)
    }
}
