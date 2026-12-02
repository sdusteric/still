import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
@testable import SnapCore
import Testing

@Suite struct StructuredOCRTests {
    @Test func tableLinesFormatAsMarkdownTable() {
        let result = OCRResult(
            imageName: "Table.png",
            language: "en-US",
            lines: [
                .init(text: "Region", confidence: 0.99, box: [0.05, 0.10, 0.15, 0.04]),
                .init(text: "Plan | Tier", confidence: 0.99, box: [0.35, 0.10, 0.20, 0.04]),
                .init(text: "Revenue", confidence: 0.99, box: [0.70, 0.10, 0.15, 0.04]),
                .init(text: "US", confidence: 0.99, box: [0.05, 0.20, 0.10, 0.04]),
                .init(text: "Pro", confidence: 0.99, box: [0.36, 0.20, 0.10, 0.04]),
                .init(text: "$120", confidence: 0.99, box: [0.71, 0.20, 0.12, 0.04]),
                .init(text: "EU", confidence: 0.99, box: [0.05, 0.30, 0.10, 0.04]),
                .init(text: "Team", confidence: 0.99, box: [0.35, 0.30, 0.12, 0.04]),
                .init(text: "$240", confidence: 0.99, box: [0.70, 0.30, 0.12, 0.04]),
            ]
        )

        let expected = [
            "| Region | Plan \\| Tier | Revenue |",
            "| --- | --- | --- |",
            "| US | Pro | $120 |",
            "| EU | Team | $240 |",
        ].joined(separator: "\n")

        let formatted = CaptureText.structuredText(result)
        #expect(formatted == StructuredOCR.Output(kind: .table, text: expected))
        #expect(CaptureText.text(result)?.contains("| --- |") == false)
    }

    @Test func indentedCodePreservesLeadingSpaces() {
        let result = OCRResult(
            imageName: "Code.png",
            language: "en-US",
            lines: [
                .init(text: "func greet(name: String) {", confidence: 0.98, box: [0.05, 0.10, 0.50, 0.04]),
                .init(text: "if !name.isEmpty {", confidence: 0.98, box: [0.09, 0.18, 0.40, 0.04]),
                .init(text: "print(name)", confidence: 0.98, box: [0.13, 0.26, 0.30, 0.04]),
                .init(text: "}", confidence: 0.98, box: [0.05, 0.34, 0.05, 0.04]),
            ]
        )

        let expected = [
            "func greet(name: String) {",
            "    if !name.isEmpty {",
            "        print(name)",
            "}",
        ].joined(separator: "\n")

        let formatted = StructuredOCR.format(result)
        #expect(formatted == StructuredOCR.Output(kind: .code, text: expected))
    }

    @Test func plainAndIdenticalBoxesStayPlain() {
        let identical = OCRResult(
            imageName: "Plain.png",
            language: "en-US",
            lines: [
                .init(text: "First line", confidence: 0.95, box: [0, 0, 1, 1]),
                .init(text: "Second line", confidence: 0.95, box: [0, 0, 1, 1]),
            ]
        )
        #expect(StructuredOCR.format(identical) == StructuredOCR.Output(kind: .plain, text: "First line\nSecond line"))

        let leftAligned = OCRResult(
            imageName: "Paragraph.png",
            language: "en-US",
            lines: [
                .init(text: "Alpha", confidence: 0.95, box: [0.05, 0.10, 0.30, 0.04]),
                .init(text: "Beta", confidence: 0.95, box: [0.05, 0.18, 0.30, 0.04]),
            ]
        )
        #expect(StructuredOCR.format(leftAligned) == StructuredOCR.Output(kind: .plain, text: "Alpha\nBeta"))
    }

    @Test func qrCodeFallbackWhenImageHasNoText() async throws {
        let payload = "https://example.com/still-qr-test"
        let tempDir = try RecallTestSupport.makeHome()
        defer { RecallTestSupport.remove(tempDir) }

        let qrURL = tempDir.appending(path: "qr.png")
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        let raw = try #require(filter.outputImage)
        let scaled = raw.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let quietZone = scaled.extent.insetBy(dx: -40, dy: -40)
        let background = CIImage(color: .white).cropped(to: quietZone)
        let composed = scaled.composited(over: background)
        try CIContext().writePNGRepresentation(
            of: composed,
            to: qrURL,
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        let detected = try await VisionBarcodeDetector().detectQRCodes(imageAt: qrURL)
        #expect(detected == [payload])

        let rig = try await IndexerRig(results: ["qr.png": []])
        defer { RecallTestSupport.remove(rig.home) }
        let pngData = try Data(contentsOf: qrURL)
        let item = try rig.history.add(
            pngData: pngData,
            fileName: "qr.png",
            mode: .area,
            scale: 2,
            sourceApp: "Preview",
            createdAt: IndexerRig.now
        )

        let readText = try await CaptureText.read(
            item,
            ocr: rig.ocr,
            recognizer: rig.recognizer,
            barcodes: VisionBarcodeDetector()
        )
        #expect(readText == payload)
    }
}
