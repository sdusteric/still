import CoreGraphics
import Foundation
import Testing
@testable import SnapCore

@Suite struct ImageStitcherTests {
    private func makePixelImage(width: Int, height: Int, fill: (Int, Int) -> (UInt8, UInt8, UInt8)) throws -> CGImage {
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 255, count: bytesPerRow * height)
        for y in 0..<height {
            for x in 0..<width {
                let idx = y * bytesPerRow + x * 4
                let (r, g, b) = fill(x, y)
                buffer[idx] = r
                buffer[idx + 1] = g
                buffer[idx + 2] = b
            }
        }
        return try #require(SyntheticImages.image(fromRGBA: buffer, width: width, height: height))
    }

    private func makePatternImage(width: Int, height: Int) throws -> CGImage {
        try makePixelImage(width: width, height: height) { x, y in
            let band = y / 8
            return (
                UInt8((y * 5 + band * 17 + x * 3) % 256),
                UInt8((y * 11 + x * 7) % 256),
                UInt8(255 - (y * 3 + x * 5) % 256)
            )
        }
    }

    private func makeSolidImage(width: Int, height: Int, rgb: (UInt8, UInt8, UInt8)) throws -> CGImage {
        let color = SyntheticImages.Pixel(red: rgb.0, green: rgb.1, blue: rgb.2)
        return try #require(SyntheticImages.solid(width: width, height: height, color: color))
    }

    private func crop(_ image: CGImage, y: Int, height: Int) throws -> CGImage {
        try #require(image.cropping(to: CGRect(x: 0, y: y, width: image.width, height: height)))
    }

    @Test func detectsExactVerticalOverlapAcrossTwoAndThreeSlices() throws {
        let source = try makePatternImage(width: 200, height: 260)
        let top = try crop(source, y: 0, height: 160)
        let bottom = try crop(source, y: 100, height: 160)

        let two = try ImageStitcher.stitch([top, bottom])
        #expect(two.overlaps == [60])
        #expect(two.image.width == 200)
        #expect(two.image.height == 260)

        let s1 = try crop(source, y: 0, height: 120)
        let s2 = try crop(source, y: 80, height: 120)
        let s3 = try crop(source, y: 150, height: 110)
        let three = try ImageStitcher.stitch([s1, s2, s3])
        #expect(three.overlaps == [40, 50])
        #expect(three.image.height == 260)
    }

    @Test func disablesOverlapAndAppliesGapWhenRequested() throws {
        let top = try makeSolidImage(width: 100, height: 80, rgb: (240, 240, 240))
        let bottom = try makeSolidImage(width: 100, height: 80, rgb: (240, 240, 240))

        let flat = try ImageStitcher.stitch([top, bottom], options: StitchOptions(gapPixels: 12))
        #expect(flat.overlaps == [0])
        #expect(flat.image.height == 172)

        let src = try makePatternImage(width: 100, height: 160)
        let a = try crop(src, y: 0, height: 100)
        let b = try crop(src, y: 60, height: 100)
        let raw = try ImageStitcher.stitch([a, b], options: StitchOptions(detectOverlap: false, gapPixels: 10))
        #expect(raw.overlaps == [0])
        #expect(raw.image.height == 210)
    }

    @Test func validatesInputsAndRejectsMismatchedWidths() throws {
        let one = try makeSolidImage(width: 100, height: 80, rgb: (10, 20, 30))
        #expect(throws: StitchError.tooFewImages) {
            _ = try ImageStitcher.stitch([one])
        }

        let wide = try makeSolidImage(width: 120, height: 80, rgb: (10, 20, 30))
        #expect(throws: StitchError.mismatchedWidth(expected: 100, got: 120, index: 1)) {
            _ = try ImageStitcher.stitch([one, wide])
        }
    }

    @Test func rejectsFalseOverlapWhenWhitePageHasSingleMismatchedTextBand() throws {
        let top = try makePixelImage(width: 120, height: 120) { _, y in
            (70..<78).contains(y) ? (20, 20, 20) : (255, 255, 255)
        }
        let bottom = try makePixelImage(width: 120, height: 120) { _, y in
            (10..<18).contains(y) ? (200, 40, 40) : (255, 255, 255)
        }

        let result = try ImageStitcher.stitch([top, bottom])
        #expect(result.overlaps == [0])
        #expect(result.image.height == 240)
    }

    @Test func prefersMaximalOverlapForPeriodicRepeatingBands() throws {
        let top = try makePixelImage(width: 120, height: 360) { _, y in
            if y < 160 { return (220, 40, 40) }
            return ((y - 160) / 10).isMultiple(of: 2) ? (240, 240, 240) : (40, 40, 40)
        }
        let bottom = try makePixelImage(width: 120, height: 360) { _, y in
            if y >= 200 { return (40, 80, 220) }
            return (y / 10).isMultiple(of: 2) ? (240, 240, 240) : (40, 40, 40)
        }
        let result = try ImageStitcher.stitch([top, bottom])
        #expect(result.overlaps == [200])
        #expect(result.image.height == 520)
    }
}
