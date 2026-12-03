import CoreGraphics
import Foundation

public enum StitchError: Error, Equatable, Sendable, CustomStringConvertible {
    case tooFewImages
    case emptyImage
    case mismatchedWidth(expected: Int, got: Int, index: Int)
    case invalidOptions(String)
    case outputTooLarge(width: Int, height: Int)
    case renderFailed

    public var description: String {
        switch self {
        case .tooFewImages:
            return "Stitch requires at least two images."
        case .emptyImage:
            return "Cannot stitch an empty image."
        case .mismatchedWidth(let expected, let got, let index):
            return "Image \(index + 1) has width \(got) px, expected \(expected) px."
        case .invalidOptions(let reason):
            return "Invalid stitch options: \(reason)"
        case .outputTooLarge(let width, let height):
            return "Stitched output \(width)x\(height) px exceeds maximum supported size."
        case .renderFailed:
            return "Failed to render stitched image."
        }
    }
}

public struct StitchOptions: Sendable, Equatable {
    public var detectOverlap: Bool
    public var minOverlapPixels: Int
    public var maxOverlapFraction: Double
    public var gapPixels: Int
    public var tolerance: UInt8

    public init(
        detectOverlap: Bool = true,
        minOverlapPixels: Int = 24,
        maxOverlapFraction: Double = 0.6,
        gapPixels: Int = 0,
        tolerance: UInt8 = 6
    ) {
        self.detectOverlap = detectOverlap
        self.minOverlapPixels = minOverlapPixels
        self.maxOverlapFraction = maxOverlapFraction
        self.gapPixels = gapPixels
        self.tolerance = tolerance
    }
}

public struct StitchResult: @unchecked Sendable {
    public let image: CGImage
    public let overlaps: [Int]

    public init(image: CGImage, overlaps: [Int]) {
        self.image = image
        self.overlaps = overlaps
    }
}

/// Concatenates same-width screenshots vertically, removing scrolled overlaps when present.
public enum ImageStitcher {
    public static let maxDimension = 32_768

    public static func stitch(_ images: [CGImage], options: StitchOptions = StitchOptions()) throws -> StitchResult {
        let width = try validateInputs(images, options: options)
        let overlaps = try measureOverlaps(images, width: width, options: options)
        let totalHeight = try computeTotalHeight(images, overlaps: overlaps, width: width, gapPixels: options.gapPixels)
        let output = try render(images, width: width, totalHeight: totalHeight, overlaps: overlaps, gapPixels: options.gapPixels)
        return StitchResult(image: output, overlaps: overlaps)
    }

    private static func validateInputs(_ images: [CGImage], options: StitchOptions) throws -> Int {
        guard images.count >= 2 else { throw StitchError.tooFewImages }
        guard options.gapPixels >= 0 else {
            throw StitchError.invalidOptions("gapPixels must be non-negative")
        }
        guard options.minOverlapPixels >= 1 else {
            throw StitchError.invalidOptions("minOverlapPixels must be at least 1")
        }
        guard options.maxOverlapFraction > 0, options.maxOverlapFraction <= 0.95 else {
            throw StitchError.invalidOptions("maxOverlapFraction must be in (0, 0.95]")
        }
        let width = images[0].width
        guard width > 0, images[0].height > 0 else { throw StitchError.emptyImage }
        guard width <= maxDimension, images[0].height <= maxDimension else {
            throw StitchError.outputTooLarge(width: width, height: images[0].height)
        }
        for index in 1..<images.count {
            let img = images[index]
            guard img.width > 0, img.height > 0 else { throw StitchError.emptyImage }
            guard img.width == width else {
                throw StitchError.mismatchedWidth(expected: width, got: img.width, index: index)
            }
            guard img.height <= maxDimension else {
                throw StitchError.outputTooLarge(width: width, height: img.height)
            }
        }
        return width
    }

    private static func measureOverlaps(_ images: [CGImage], width: Int, options: StitchOptions) throws -> [Int] {
        guard options.detectOverlap else {
            return Array(repeating: 0, count: images.count - 1)
        }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)
        guard var prevBuffer = ScrollStitcher.rgba(images[0], colorSpace: srgb) else {
            throw StitchError.renderFailed
        }
        var overlaps: [Int] = []
        overlaps.reserveCapacity(images.count - 1)
        for index in 0..<(images.count - 1) {
            guard let nextBuffer = ScrollStitcher.rgba(images[index + 1], colorSpace: srgb) else {
                throw StitchError.renderFailed
            }
            let overlap = detectPairOverlap(
                topPixels: prevBuffer,
                topHeight: images[index].height,
                bottomPixels: nextBuffer,
                bottomHeight: images[index + 1].height,
                width: width,
                options: options
            )
            overlaps.append(overlap)
            prevBuffer = nextBuffer
        }
        return overlaps
    }

    private static func computeTotalHeight(
        _ images: [CGImage],
        overlaps: [Int],
        width: Int,
        gapPixels: Int
    ) throws -> Int {
        var totalHeight = images[0].height
        for index in 1..<images.count {
            let overlap = overlaps[index - 1]
            let gap = overlap == 0 ? gapPixels : 0
            let step = images[index].height - overlap
            let (withStep, ov1) = totalHeight.addingReportingOverflow(step)
            let (nextTotal, ov2) = withStep.addingReportingOverflow(gap)
            guard !ov1, !ov2, nextTotal > 0, nextTotal <= maxDimension else {
                let reported = (ov1 || ov2) ? Int.max : nextTotal
                throw StitchError.outputTooLarge(width: width, height: reported)
            }
            totalHeight = nextTotal
        }
        return totalHeight
    }

    private static func makeOutputContext(for first: CGImage, width: Int, height: Int) -> CGContext? {
        let preferred = Flattener.outputColorSpace(for: first)
        if let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: preferred, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            return ctx
        }
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    private static func render(
        _ images: [CGImage],
        width: Int,
        totalHeight: Int,
        overlaps: [Int],
        gapPixels: Int
    ) throws -> CGImage {
        guard let context = makeOutputContext(for: images[0], width: width, height: totalHeight) else {
            throw StitchError.renderFailed
        }
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0))
        context.fill(CGRect(x: 0, y: 0, width: width, height: totalHeight))
        context.setBlendMode(.copy)

        var topCursor = 0
        for (index, img) in images.enumerated() {
            if index > 0 {
                let overlap = overlaps[index - 1]
                let gap = overlap == 0 ? gapPixels : 0
                topCursor = topCursor - overlap + gap
            }
            let yFromBottom = totalHeight - topCursor - img.height
            context.draw(img, in: CGRect(x: 0, y: yFromBottom, width: width, height: img.height))
            topCursor += img.height
        }
        guard let outImage = context.makeImage() else { throw StitchError.renderFailed }
        return outImage
    }

    private static func rgbDiff(_ a: [UInt8], _ offsetA: Int, _ b: [UInt8], _ offsetB: Int) -> Int {
        abs(Int(a[offsetA]) - Int(b[offsetB]))
            + abs(Int(a[offsetA + 1]) - Int(b[offsetB + 1]))
            + abs(Int(a[offsetA + 2]) - Int(b[offsetB + 2]))
    }

    private static func meanRowDiff(
        _ top: [UInt8], rowOffsetA: Int,
        _ bottom: [UInt8], rowOffsetB: Int,
        cols: [Int]
    ) -> Double {
        var sum = 0
        for col in cols {
            sum += rgbDiff(top, rowOffsetA + col * 4, bottom, rowOffsetB + col * 4)
        }
        return Double(sum) / Double(max(1, cols.count * 3))
    }

    private static func detectPairOverlap(
        topPixels: [UInt8],
        topHeight: Int,
        bottomPixels: [UInt8],
        bottomHeight: Int,
        width: Int,
        options: StitchOptions
    ) -> Int {
        let limitByFraction = Int((Double(min(topHeight, bottomHeight)) * options.maxOverlapFraction).rounded(.down))
        let maxOverlap = min(limitByFraction, min(topHeight, bottomHeight) - 1)
        let minOverlap = options.minOverlapPixels
        guard maxOverlap >= minOverlap, width > 0 else { return 0 }

        let quickCols = Array(stride(from: 0, to: width, by: max(1, width / 16)))
        let fullCols = Array(stride(from: 0, to: width, by: max(1, width / 128)))
        let rowBytes = width * 4
        let tol = Int(options.tolerance)
        let fastRowLimit = Double(max(tol * 2, 12))
        let maxRowError = Double(max(tol * 2, 12))
        let minVarianceError = Double(max(tol + 4, 8))

        var best: (overlap: Int, error: Double)?

        for overlap in minOverlap...maxOverlap {
            let topStart = topHeight - overlap
            let probeRows = [0, overlap / 2, overlap - 1]
            let quickOK = probeRows.allSatisfy { r in
                meanRowDiff(topPixels, rowOffsetA: (topStart + r) * rowBytes,
                            bottomPixels, rowOffsetB: r * rowBytes, cols: quickCols) <= fastRowLimit
            }
            guard quickOK else { continue }

            let rowStep = max(1, overlap / 128)
            var totalRowError = 0.0
            var rowCount = 0
            var variedRows = 0
            var rejected = false
            let refOffset = topStart * rowBytes

            for r in stride(from: 0, to: overlap, by: rowStep) {
                let err = meanRowDiff(topPixels, rowOffsetA: (topStart + r) * rowBytes,
                                      bottomPixels, rowOffsetB: r * rowBytes, cols: fullCols)
                if err > maxRowError {
                    rejected = true
                    break
                }
                if meanRowDiff(topPixels, rowOffsetA: (topStart + r) * rowBytes,
                               topPixels, rowOffsetB: refOffset, cols: fullCols) >= minVarianceError {
                    variedRows += 1
                }
                totalRowError += err
                rowCount += 1
            }

            guard !rejected, rowCount > 0, variedRows >= 2 else { continue }
            let meanError = totalRowError / Double(rowCount)
            guard meanError <= Double(tol) else { continue }
            if best.map({ meanError + 0.25 < $0.error }) ?? true {
                best = (overlap, meanError)
            }
        }
        return best?.overlap ?? 0
    }
}
