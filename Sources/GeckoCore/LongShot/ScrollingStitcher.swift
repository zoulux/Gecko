import AppKit
import CoreGraphics
import Foundation

public enum LongShotDirection: String, CaseIterable, Codable, Sendable {
    case vertical = "vertical"
    case horizontal = "horizontal"

    public var localizedName: String {
        switch self {
        case .vertical:   return tr("纵向滚动", "Vertical")
        case .horizontal: return tr("横向滚动", "Horizontal")
        }
    }
}

public enum StitchFrameOutcome: Equatable, Sendable {
    case initialized(width: Int, height: Int)
    case unchanged
    case scrolledBackward
    case appended(addedPixels: Int, totalLength: Int)
    case overlapLost
    case reachedMaxLimit
}

/// Compact per-row visual signature (24 luminance & chroma bins + texture edge energy)
/// enabling <2ms coarse-to-fine Retina scroll offset detection while ignoring scrollbars & flat whitespace.
private struct FrameSignatures {
    static let binCount = 24

    let width: Int
    let height: Int
    let xStart: Int
    let xEnd: Int
    /// Pre-multiplied RGBA top-to-bottom pixel bytes (`width * height * 4`)
    let rgba: [UInt8]
    /// `height * binCount` luminance values (`0...255`)
    let lumaBins: [Float]
    /// `height * binCount` red-minus-blue chroma values (`-255...255`)
    let chromaBins: [Float]
    /// Per-row texture + vertical edge energy (`>= 0`)
    let rowEnergy: [Float]

    init?(cgImage: CGImage, transposeForHorizontal: Bool) {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW >= 16, srcH >= 16 else { return nil }

        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var srcBytes = [UInt8](repeating: 0, count: srcW * srcH * 4)
        let drew = srcBytes.withUnsafeMutableBytes { rawPtr -> Bool in
            guard let base = rawPtr.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: srcW,
                      height: srcH,
                      bitsPerComponent: 8,
                      bytesPerRow: srcW * 4,
                      space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }
            ctx.interpolationQuality = .none
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
            return true
        }
        guard drew else { return nil }

        let w: Int
        let h: Int
        let pixels: [UInt8]
        if transposeForHorizontal {
            // Transpose (x, y) -> (x' = y, y' = x) so left-to-right horizontal scrolling maps 1:1 to top-to-bottom vertical scrolling!
            w = srcH
            h = srcW
            var transposed = [UInt8](repeating: 0, count: w * h * 4)
            srcBytes.withUnsafeBufferPointer { sPtr in
                transposed.withUnsafeMutableBufferPointer { dPtr in
                    for sy in 0..<srcH {
                        let sRowOffset = sy * srcW * 4
                        for sx in 0..<srcW {
                            let sIdx = sRowOffset + sx * 4
                            // (x' = sy, y' = sx)
                            let dIdx = (sx * w + sy) * 4
                            dPtr[dIdx]     = sPtr[sIdx]
                            dPtr[dIdx + 1] = sPtr[sIdx + 1]
                            dPtr[dIdx + 2] = sPtr[sIdx + 2]
                            dPtr[dIdx + 3] = sPtr[sIdx + 3]
                        }
                    }
                }
            }
            pixels = transposed
        } else {
            w = srcW
            h = srcH
            pixels = srcBytes
        }

        self.width = w
        self.height = h
        self.rgba = pixels

        // Exclude left border & right scrollbar gutter (~6% right margin, min 18px when wide enough)
        let leftMargin = min(w / 8, max(2, w / 28))
        let rightMargin = min(w / 5, max(18, w / 16))
        let xs = leftMargin
        let xe = max(xs + Self.binCount, w - rightMargin)
        self.xStart = xs
        self.xEnd = min(w, xe)

        let xStartLocal = xs
        let span = max(1, self.xEnd - xStartLocal)
        let bins = Self.binCount
        var lBins = [Float](repeating: 0, count: h * bins)
        var cBins = [Float](repeating: 0, count: h * bins)
        var hVar = [Float](repeating: 0, count: h)

        pixels.withUnsafeBufferPointer { ptr in
            for y in 0..<h {
                let rowBase = y * w * 4
                let binBase = y * bins
                var rowSum: Float = 0
                var rowSqSum: Float = 0

                for b in 0..<bins {
                    let bx0 = xStartLocal + (b * span) / bins
                    let bx1 = max(bx0 + 1, xStartLocal + ((b + 1) * span) / bins)
                    // Sample every 2nd pixel inside bin for cache-friendly speed
                    var lSum: Float = 0
                    var cSum: Float = 0
                    var cnt: Float = 0
                    var x = bx0
                    while x < bx1 {
                        let p = rowBase + x * 4
                        let r = Float(ptr[p])
                        let g = Float(ptr[p + 1])
                        let bl = Float(ptr[p + 2])
                        lSum += 0.299 * r + 0.587 * g + 0.114 * bl
                        cSum += (r - bl)
                        cnt += 1
                        x += 2
                    }
                    let inv = 1.0 / max(1.0, cnt)
                    let lMean = lSum * inv
                    lBins[binBase + b] = lMean
                    cBins[binBase + b] = cSum * inv
                    rowSum += lMean
                    rowSqSum += lMean * lMean
                }

                let mean = rowSum / Float(bins)
                let variance = max(0, rowSqSum / Float(bins) - mean * mean)
                hVar[y] = sqrt(variance)
            }
        }

        self.lumaBins = lBins
        self.chromaBins = cBins

        var energy = [Float](repeating: 0, count: h)
        for y in 0..<h {
            var vGrad: Float = 0
            if y > 0 {
                let cur = y * bins
                let prv = (y - 1) * bins
                var diff: Float = 0
                for b in 0..<bins {
                    diff += abs(lBins[cur + b] - lBins[prv + b])
                }
                vGrad = diff / Float(bins)
            }
            energy[y] = 0.55 * hVar[y] + 1.15 * vGrad
        }
        self.rowEnergy = energy
    }

    @inline(__always)
    func signatureRowDiff(_ rowA: Int, against other: FrameSignatures, rowB: Int) -> Float {
        let bins = Self.binCount
        let baseA = rowA * bins
        let baseB = rowB * bins
        var sum: Float = 0
        for b in 0..<bins {
            let dl = abs(lumaBins[baseA + b] - other.lumaBins[baseB + b])
            let dc = abs(chromaBins[baseA + b] - other.chromaBins[baseB + b]) * 0.35
            sum += dl + dc
        }
        return sum / Float(bins)
    }

    /// High-precision pixel SAD between `self[rowA]` and `other[rowB]` across `xStart..<xEnd`.
    func exactRowPixelSAD(_ rowA: Int, against other: FrameSignatures, rowB: Int) -> Float {
        let baseA = rowA * width * 4
        let baseB = rowB * other.width * 4
        var diffSum: Int = 0
        var count: Int = 0
        var x = xStart
        let step = max(1, (xEnd - xStart) / 96)
        while x < xEnd {
            let pA = baseA + x * 4
            let pB = baseB + x * 4
            diffSum += abs(Int(rgba[pA]) - Int(other.rgba[pB]))
            diffSum += abs(Int(rgba[pA + 1]) - Int(other.rgba[pB + 1]))
            diffSum += abs(Int(rgba[pA + 2]) - Int(other.rgba[pB + 2]))
            count += 3
            x += step
        }
        return count > 0 ? Float(diffSum) / Float(count) : 255.0
    }
}

/// Real-time vertical & horizontal scrolling screenshot stitcher with sticky header/footer & scrollbar isolation.
public final class ScrollingStitcher {
    public let direction: LongShotDirection
    public let maxTotalPixels: Int

    public private(set) var frameWidth: Int = 0
    public private(set) var singleFrameLength: Int = 0
    public private(set) var stitchedFrameCount: Int = 0

    private var previousFrame: FrameSignatures?
    /// Accumulated content RGBA bytes (`frameWidth * contentRows * 4`, excluding `committedFooterRows`)
    private var contentRGBA: [UInt8] = []
    private var contentRows: Int = 0
    /// Detected stationary sticky-footer height in physical pixels (kept once at the end of the stitched output)
    private var committedFooterRows: Int = 0
    private var latestFooterRGBA: [UInt8] = []
    private var committedHeaderRows: Int = 0

    public init(direction: LongShotDirection = .vertical, maxTotalPixels: Int = 28_000) {
        self.direction = direction
        self.maxTotalPixels = maxTotalPixels
    }

    public var totalStitchedLength: Int {
        contentRows + committedFooterRows
    }

    public var outputPixelSize: CGSize {
        guard frameWidth > 0, totalStitchedLength > 0 else { return .zero }
        switch direction {
        case .vertical:
            return CGSize(width: frameWidth, height: totalStitchedLength)
        case .horizontal:
            return CGSize(width: totalStitchedLength, height: frameWidth)
        }
    }

    public func reset() {
        frameWidth = 0
        singleFrameLength = 0
        stitchedFrameCount = 0
        previousFrame = nil
        contentRGBA.removeAll(keepingCapacity: false)
        contentRows = 0
        committedFooterRows = 0
        latestFooterRGBA.removeAll(keepingCapacity: false)
        committedHeaderRows = 0
    }

    /// Feeds the next captured region frame into the stitcher.
    @discardableResult
    public func appendFrame(_ cgImage: CGImage) -> StitchFrameOutcome {
        let isHoriz = (direction == .horizontal)
        guard let curr = FrameSignatures(cgImage: cgImage, transposeForHorizontal: isHoriz) else {
            return .unchanged
        }

        // First frame initializes the stitched canvas!
        guard let prev = previousFrame, curr.width == frameWidth, curr.height == singleFrameLength else {
            self.frameWidth = curr.width
            self.singleFrameLength = curr.height
            self.previousFrame = curr
            self.contentRGBA = curr.rgba
            self.contentRows = curr.height
            self.committedFooterRows = 0
            self.latestFooterRGBA = []
            self.committedHeaderRows = 0
            self.stitchedFrameCount = 1
            return .initialized(
                width: Int(outputPixelSize.width),
                height: Int(outputPixelSize.height)
            )
        }

        if totalStitchedLength >= maxTotalPixels {
            return .reachedMaxLimit
        }

        let H = curr.height
        let W = curr.width

        // 1. Measure per-row zero-shift difference to detect stationary frames & sticky headers/footers
        var sameRowDiff = [Float](repeating: 0, count: H)
        var interiorDiffSum: Float = 0
        var interiorWeightSum: Float = 0
        let midStart = H / 6
        let midEnd = max(midStart + 1, H - H / 6)

        for y in 0..<H {
            let d = curr.signatureRowDiff(y, against: prev, rowB: y)
            sameRowDiff[y] = d
            if y >= midStart && y < midEnd {
                let w = 1.0 + 0.4 * (curr.rowEnergy[y] + prev.rowEnergy[y])
                interiorDiffSum += d * w
                interiorWeightSum += w
            }
        }

        let zeroShiftScore = interiorDiffSum / max(1.0, interiorWeightSum)
        if zeroShiftScore < 1.6 {
            return .unchanged
        }

        // 2. Estimate candidate stationary header/footer bands (max 32% of viewport each)
        let maxStaticBand = min(H / 3, (H * 32) / 100)
        var candHeader = 0
        while candHeader < maxStaticBand && sameRowDiff[candHeader] < 3.0 {
            candHeader += 1
        }
        var candFooter = 0
        while candFooter < maxStaticBand && sameRowDiff[H - 1 - candFooter] < 3.0 {
            candFooter += 1
        }

        let searchTop = min(H / 3, max(committedHeaderRows, candHeader))
        let searchBottom = max((H * 2) / 3, H - max(committedFooterRows, candFooter))
        let activeH = searchBottom - searchTop
        guard activeH >= 24 else { return .unchanged }

        let minOverlap = max(20, activeH / 6)
        let maxForwardShift = max(4, activeH - minOverlap)

        func evaluateShift(_ shift: Int) -> Float {
            // `curr[y]` matches `prev[y + shift]`
            let y0 = max(searchTop, searchTop - shift)
            let y1 = min(searchBottom, searchBottom - shift)
            guard y1 - y0 >= minOverlap else { return 999.0 }

            var weightedDiff: Float = 0
            var totalWeight: Float = 0
            // Stride by 2 rows when overlap is tall for <1ms speed
            let rowStep = (y1 - y0 > 180) ? 2 : 1
            var y = y0
            while y < y1 {
                let py = y + shift
                let d = curr.signatureRowDiff(y, against: prev, rowB: py)
                let e = curr.rowEnergy[y] + prev.rowEnergy[py]
                let w: Float = 0.6 + min(14.0, 0.65 * e)
                weightedDiff += d * w
                totalWeight += w
                y += rowStep
            }
            return weightedDiff / max(1.0, totalWeight)
        }

        // 3. Coarse forward search (`step = 3`) + backward scroll guard
        var topCandidates: [(shift: Int, score: Float)] = []
        var s = 2
        while s <= maxForwardShift {
            let sc = evaluateShift(s)
            topCandidates.append((s, sc))
            s += 3
        }
        topCandidates.sort { $0.score < $1.score }

        // Refine around top 3 coarse minima at 1-pixel step
        var bestShift = 0
        var bestSigScore: Float = 999.0
        var visited = Set<Int>()
        for cand in topCandidates.prefix(3) {
            let lo = max(1, cand.shift - 4)
            let hi = min(maxForwardShift, cand.shift + 4)
            for fineS in lo...hi where visited.insert(fineS).inserted {
                let sc = evaluateShift(fineS)
                if sc < bestSigScore {
                    bestSigScore = sc
                    bestShift = fineS
                }
            }
        }

        // Check if user actually scrolled backward/upward (`shift < 0`) relative to high-water mark `prev`
        let maxBackShift = max(4, activeH - minOverlap)
        var backCandidates: [(shift: Int, score: Float)] = []
        var backS = -2
        while backS >= -maxBackShift {
            backCandidates.append((backS, evaluateShift(backS)))
            backS -= 3
        }
        backCandidates.sort { $0.score < $1.score }

        var bestBackScore: Float = 999.0
        var visitedBack = Set<Int>()
        for cand in backCandidates.prefix(3) {
            let lo = max(-maxBackShift, cand.shift - 4)
            let hi = min(-1, cand.shift + 4)
            for fineBack in lo...hi where visitedBack.insert(fineBack).inserted {
                let sc = evaluateShift(fineBack)
                if sc < bestBackScore {
                    bestBackScore = sc
                }
            }
        }
        if bestBackScore + 0.8 < bestSigScore && bestBackScore < 12.0 {
            // Keep `self.previousFrame` anchored at the high-water mark so scrolling back down doesn't duplicate already-captured rows!
            return .scrolledBackward
        }

        // 4. Pixel-exact 1px refinement around `bestShift` using full-resolution RGBA bytes
        if bestShift >= 1 {
            var bestPxScore: Float = 999.0
            var refinedShift = bestShift
            let rLo = max(1, bestShift - 2)
            let rHi = min(maxForwardShift, bestShift + 2)
            for candidateS in rLo...rHi {
                let y0 = searchTop
                let y1 = searchBottom - candidateS
                guard y1 - y0 >= minOverlap else { continue }
                let sampleStride = max(1, (y1 - y0) / 36)
                var pxSum: Float = 0
                var pxWeight: Float = 0
                var y = y0
                while y < y1 {
                    let py = y + candidateS
                    let w: Float = 0.8 + min(12.0, curr.rowEnergy[y] + prev.rowEnergy[py])
                    pxSum += curr.exactRowPixelSAD(y, against: prev, rowB: py) * w
                    pxWeight += w
                    y += sampleStride
                }
                let avgPx = pxSum / max(1.0, pxWeight)
                if avgPx < bestPxScore {
                    bestPxScore = avgPx
                    refinedShift = candidateS
                }
            }
            bestShift = refinedShift
        }

        // Validate match confidence
        guard bestShift >= 2 else {
            return .unchanged
        }
        let isConfidentMatch = (bestSigScore < 19.0) && (bestSigScore < zeroShiftScore * 0.72 || bestSigScore < 5.5)
        guard isConfidentMatch else {
            return .overlapLost
        }

        // 5. Commit true sticky header / sticky footer only when stationary band contains real UI texture!
        if bestShift >= 8 {
            if candHeader > committedHeaderRows {
                let maxHeaderEdge = curr.rowEnergy[0..<candHeader].max() ?? 0
                if maxHeaderEdge > 6.5 {
                    committedHeaderRows = candHeader
                }
            }
            if candFooter > committedFooterRows {
                let footerSliceStart = H - candFooter
                let maxFooterEdge = curr.rowEnergy[footerSliceStart..<H].max() ?? 0
                if maxFooterEdge > 6.5 {
                    let extraFooterToTrim = candFooter - committedFooterRows
                    if contentRows > extraFooterToTrim + 16 {
                        contentRows -= extraFooterToTrim
                        contentRGBA.removeLast(extraFooterToTrim * W * 4)
                        committedFooterRows = candFooter
                    }
                }
            }
        }

        // 6. Splice newly scrolled slice `curr[newStart ..< newEnd]` onto `contentRGBA`!
        let newEnd = H - committedFooterRows
        let clampedAdd = min(bestShift, min(newEnd, maxTotalPixels - totalStitchedLength))
        guard clampedAdd >= 1 else {
            return .reachedMaxLimit
        }
        let newStart = newEnd - clampedAdd
        let byteStart = newStart * W * 4
        let byteEnd = newEnd * W * 4
        contentRGBA.append(contentsOf: curr.rgba[byteStart..<byteEnd])
        contentRows += clampedAdd

        if committedFooterRows > 0 {
            let fByteStart = (H - committedFooterRows) * W * 4
            latestFooterRGBA = Array(curr.rgba[fByteStart..<(H * W * 4)])
        } else {
            latestFooterRGBA = []
        }

        self.previousFrame = curr
        self.stitchedFrameCount += 1
        return .appended(addedPixels: clampedAdd, totalLength: totalStitchedLength)
    }

    /// Renders the full stitched (and optionally start/end trimmed, `0.0 ... 1.0`) `CGImage`.
    public func renderStitchedImage(trimStartRatio: Double = 0.0, trimEndRatio: Double = 1.0) -> CGImage? {
        let totalRows = totalStitchedLength
        guard frameWidth > 0, totalRows >= 2 else { return nil }

        let sRatio = max(0.0, min(0.95, trimStartRatio))
        let eRatio = max(sRatio + 0.02, min(1.0, trimEndRatio))
        let startRow = max(0, min(totalRows - 2, Int(round(Double(totalRows) * sRatio))))
        let endRow = max(startRow + 2, min(totalRows, Int(round(Double(totalRows) * eRatio))))
        let slicedRows = endRow - startRow

        var combinedSlice = [UInt8]()
        combinedSlice.reserveCapacity(frameWidth * slicedRows * 4)

        let rowBytes = frameWidth * 4
        if startRow < contentRows {
            let cEnd = min(endRow, contentRows)
            combinedSlice.append(contentsOf: contentRGBA[(startRow * rowBytes)..<(cEnd * rowBytes)])
        }
        if endRow > contentRows && committedFooterRows > 0 && !latestFooterRGBA.isEmpty {
            let fStart = max(0, startRow - contentRows)
            let fEnd = min(committedFooterRows, endRow - contentRows)
            if fEnd > fStart {
                combinedSlice.append(contentsOf: latestFooterRGBA[(fStart * rowBytes)..<(fEnd * rowBytes)])
            }
        }

        let outW: Int
        let outH: Int
        var finalBytes: [UInt8]

        if direction == .horizontal {
            // Inverse transpose: (x' = y, y' = x) restores wide horizontal image!
            outW = slicedRows
            outH = frameWidth
            var untransposed = [UInt8](repeating: 0, count: outW * outH * 4)
            combinedSlice.withUnsafeBufferPointer { sPtr in
                untransposed.withUnsafeMutableBufferPointer { dPtr in
                    for sy in 0..<slicedRows {
                        let sRowBase = sy * frameWidth * 4
                        for sx in 0..<frameWidth {
                            let sIdx = sRowBase + sx * 4
                            // (outX = sy, outY = sx)
                            let dIdx = (sx * outW + sy) * 4
                            dPtr[dIdx]     = sPtr[sIdx]
                            dPtr[dIdx + 1] = sPtr[sIdx + 1]
                            dPtr[dIdx + 2] = sPtr[sIdx + 2]
                            dPtr[dIdx + 3] = sPtr[sIdx + 3]
                        }
                    }
                }
            }
            finalBytes = untransposed
        } else {
            outW = frameWidth
            outH = slicedRows
            finalBytes = combinedSlice
        }

        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return finalBytes.withUnsafeMutableBytes { rawPtr -> CGImage? in
            guard let base = rawPtr.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: outW,
                      height: outH,
                      bitsPerComponent: 8,
                      bytesPerRow: outW * 4,
                      space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return nil
            }
            return ctx.makeImage()
        }
    }
}
