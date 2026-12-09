import CoreGraphics
import Foundation
import SnapCore

/// `snapctl stitch <img1> <img2> [...] --out <out.png> [--no-overlap] [--gap N] [--force] [--json]`
enum StitchCommand {
    struct Report: Encodable {
        var output: String
        var width: Int
        var height: Int
        var inputs: Int
        var overlaps: [Int]
    }

    private struct FileIdentity: Equatable {
        let dev: NSNumber
        let ino: NSNumber

        init?(_ url: URL) {
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let dev = attrs[.systemNumber] as? NSNumber,
                  let ino = attrs[.systemFileNumber] as? NSNumber else {
                return nil
            }
            self.dev = dev
            self.ino = ino
        }
    }

    static func run(_ arguments: [String]) async -> Int32 {
        do {
            let parsed = try CommandArguments(arguments)
            let allowedFlags: Set<String> = ["--no-overlap", "--force", "--json"]
            if let unknownFlag = parsed.flags.first(where: { !allowedFlags.contains($0) }) {
                throw UsageError("unknown option: \(unknownFlag)")
            }
            let allowedOptions: Set<String> = ["--out", "--gap"]
            if let unknownOption = parsed.options.keys.first(where: { !allowedOptions.contains($0) }) {
                throw UsageError("unknown option: \(unknownOption)")
            }
            let inputPaths = parsed.positional
            guard inputPaths.count >= 2 else {
                throw UsageError("stitch needs at least two input images")
            }
            let output = try parsed.outputURL()

            var gap = 0
            if let gapText = parsed.options["--gap"] {
                guard let value = Int(gapText), value >= 0 else {
                    throw UsageError("--gap needs a non-negative integer")
                }
                gap = value
            }

            let inputURLs = inputPaths.map { URL(filePath: $0).standardizedFileURL }
            let resolvedOut = output.standardizedFileURL.resolvingSymlinksInPath()
            if output.hasDirectoryPath {
                throw UsageError("--out cannot be a directory")
            }
            let fileManager = FileManager.default
            let outPath = output.path(percentEncoded: false)
            var isDir: ObjCBool = false
            let targetExists = fileManager.fileExists(atPath: outPath, isDirectory: &isDir)
            let entryExists = targetExists || ((try? fileManager.attributesOfItem(atPath: outPath)) != nil)
            if entryExists {
                if targetExists && isDir.boolValue {
                    throw UsageError("--out cannot be a directory")
                }
                if !parsed.flags.contains("--force") {
                    throw UsageError("--out already exists (pass --force to overwrite)")
                }
                if targetExists, let outID = FileIdentity(output) {
                    for src in inputURLs where FileIdentity(src) == outID {
                        throw UsageError("--out cannot overwrite an input image")
                    }
                }
            }
            for src in inputURLs where src.resolvingSymlinksInPath() == resolvedOut {
                throw UsageError("--out cannot overwrite an input image")
            }

            var capturedImages: [CGImage] = []
            var expectedScale: Double?
            for url in inputURLs {
                let loaded = try PNGReader.read(url)
                if let expected = expectedScale, abs(loaded.scale - expected) > 0.01 {
                    throw UsageError("input images must share the same DPI scale (\(expected)x vs \(loaded.scale)x)")
                }
                expectedScale = expectedScale ?? loaded.scale
                capturedImages.append(loaded.cgImage)
            }

            let options = StitchOptions(
                detectOverlap: !parsed.flags.contains("--no-overlap"),
                gapPixels: gap
            )
            let result = try ImageStitcher.stitch(capturedImages, options: options)
            try PNGWriter.write(result.image, scale: expectedScale ?? 1.0, to: output)

            let report = Report(
                output: output.path(percentEncoded: false),
                width: result.image.width,
                height: result.image.height,
                inputs: capturedImages.count,
                overlaps: result.overlaps
            )
            if parsed.json {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                let data = try encoder.encode(report)
                print(String(decoding: data, as: UTF8.self))
            } else {
                print("\(report.output) (\(report.width)x\(report.height), overlaps: \(report.overlaps))")
            }
            return 0
        } catch {
            return exitStatus(for: error)
        }
    }
}
