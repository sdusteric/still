import CoreGraphics
import Foundation
import Vision

/// Detects QR code payloads in an image on this Mac. Vision in the app; a fake in tests.
public protocol BarcodeDetector: Sendable {
    func detectQRCodes(imageAt url: URL) async throws -> [String]
    func detectQRCodes(cgImage: CGImage) async throws -> [String]
}

extension BarcodeDetector {
    public func detectQRCodes(cgImage: CGImage) async throws -> [String] { [] }
}

/// Offline Vision QR code detector.
public struct VisionBarcodeDetector: BarcodeDetector {
    public init() {}

    public func detectQRCodes(imageAt url: URL) async throws -> [String] {
        var request = DetectBarcodesRequest()
        request.symbologies = [.qr]
        return Self.payloads(from: try await request.perform(on: url))
    }

    public func detectQRCodes(cgImage: CGImage) async throws -> [String] {
        var request = DetectBarcodesRequest()
        request.symbologies = [.qr]
        return Self.payloads(from: try await request.perform(on: cgImage))
    }

    private static func payloads(from observations: [BarcodeObservation]) -> [String] {
        var seen: Set<String> = []
        var payloads: [String] = []
        for observation in observations {
            guard let payload = observation.payloadString?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !payload.isEmpty,
                  seen.insert(payload).inserted
            else { continue }
            payloads.append(payload)
        }
        return payloads
    }
}

/// Formats OCR lines into structured text (Markdown tables or indented code) when geometry fits,
/// falling back to plain reading-order lines.
public enum StructuredOCR {
    public enum Kind: String, Sendable, Equatable {
        case plain
        case table
        case code
    }

    public struct Output: Sendable, Equatable {
        public var kind: Kind
        public var text: String

        public init(kind: Kind, text: String) {
            self.kind = kind
            self.text = text
        }
    }

    private struct PositionedLine {
        var text: String
        var x: Double
        var y: Double
        var width: Double
        var height: Double

        var maxY: Double { y + height }
        var centerY: Double { y + height / 2 }
    }

    public static func format(_ result: OCRResult) -> Output? {
        guard let plainText = CaptureText.text(result) else { return nil }
        let kept = result.lines.compactMap { line -> (text: String, box: [Double])? in
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            return (trimmed, line.box)
        }

        if let positioned = validPositionedLines(from: kept) {
            if let table = formatTable(positioned) {
                return Output(kind: .table, text: table)
            }
            if let code = formatIndentedCode(positioned) {
                return Output(kind: .code, text: code)
            }
        }

        return Output(kind: .plain, text: plainText)
    }

    private static func validPositionedLines(
        from lines: [(text: String, box: [Double])]
    ) -> [PositionedLine]? {
        var result: [PositionedLine] = []
        result.reserveCapacity(lines.count)
        for line in lines {
            guard line.box.count == 4 else { return nil }
            let x = line.box[0]
            let y = line.box[1]
            let w = line.box[2]
            let h = line.box[3]
            guard x.isFinite, y.isFinite, w.isFinite, h.isFinite,
                  x >= -0.05, x <= 1.05, y >= -0.05, y <= 1.05,
                  w > 0, w <= 1.1, h > 0, h <= 1.1 else {
                return nil
            }
            result.append(PositionedLine(text: line.text, x: x, y: y, width: w, height: h))
        }
        return result
    }

    private static func formatTable(_ lines: [PositionedLine]) -> String? {
        let rows = groupIntoVisualRows(lines)
        guard rows.count >= 2 else { return nil }

        let multiColumnRows = rows.filter { $0.count >= 2 }.count
        guard multiColumnRows >= 2, multiColumnRows * 3 >= rows.count * 2 else { return nil }

        for row in rows where row.count >= 2 {
            for index in 1..<row.count {
                if row[index].x < row[index - 1].x + 0.04 {
                    return nil
                }
            }
        }

        let anchors = clusterColumnAnchors(rows.flatMap { $0.map(\.x) }, tolerance: 0.03)
        guard anchors.count >= 2 else { return nil }

        let formattedRows: [[String]] = rows.map { row in
            var cells = Array(repeating: [String](), count: anchors.count)
            for item in row {
                let colIndex = nearestColumnIndex(for: item.x, anchors: anchors)
                cells[colIndex].append(item.text)
            }
            return cells.map { parts in
                parts.joined(separator: " ").replacingOccurrences(of: "|", with: "\\|")
            }
        }

        let header = "| " + formattedRows[0].joined(separator: " | ") + " |"
        let separator = "| " + Array(repeating: "---", count: anchors.count).joined(separator: " | ") + " |"
        let body = formattedRows.dropFirst().map { row in
            "| " + row.joined(separator: " | ") + " |"
        }
        return ([header, separator] + body).joined(separator: "\n")
    }

    private static func groupIntoVisualRows(_ lines: [PositionedLine]) -> [[PositionedLine]] {
        let sorted = lines.sorted { lhs, rhs in
            if abs(lhs.centerY - rhs.centerY) > 1e-9 {
                return lhs.centerY < rhs.centerY
            }
            return lhs.x < rhs.x
        }

        struct RowAccumulator {
            var minY: Double
            var maxY: Double
            var items: [PositionedLine]

            var height: Double { maxY - minY }
        }

        var groups: [RowAccumulator] = []
        for line in sorted {
            if var last = groups.last {
                let overlap = min(last.maxY, line.maxY) - max(last.minY, line.y)
                let minHeight = min(line.height, last.height)
                if overlap >= 0.5 * minHeight {
                    last.items.append(line)
                    last.minY = min(last.minY, line.y)
                    last.maxY = max(last.maxY, line.maxY)
                    groups[groups.count - 1] = last
                    continue
                }
            }
            groups.append(RowAccumulator(minY: line.y, maxY: line.maxY, items: [line]))
        }

        return groups.map { group in
            group.items.sorted { $0.x < $1.x }
        }
    }

    private static func clusterColumnAnchors(_ values: [Double], tolerance: Double) -> [Double] {
        let sorted = values.sorted()
        var clusters: [(sum: Double, count: Int)] = []
        for value in sorted {
            if var last = clusters.last {
                let mean = last.sum / Double(last.count)
                if abs(value - mean) <= tolerance {
                    last.sum += value
                    last.count += 1
                    clusters[clusters.count - 1] = last
                    continue
                }
            }
            clusters.append((sum: value, count: 1))
        }
        return clusters.map { $0.sum / Double($0.count) }
    }

    private static func nearestColumnIndex(for x: Double, anchors: [Double]) -> Int {
        var bestIndex = 0
        var bestDistance = abs(x - anchors[0])
        for index in 1..<anchors.count {
            let distance = abs(x - anchors[index])
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }
        return bestIndex
    }

    private static func formatIndentedCode(_ lines: [PositionedLine]) -> String? {
        guard lines.count >= 2 else { return nil }
        let vertical = lines.sorted { lhs, rhs in
            if abs(lhs.y - rhs.y) > 1e-9 {
                return lhs.y < rhs.y
            }
            return lhs.x < rhs.x
        }

        for index in 1..<vertical.count {
            let prev = vertical[index - 1]
            let curr = vertical[index]
            let overlap = min(prev.maxY, curr.maxY) - max(prev.y, curr.y)
            let minHeight = min(prev.height, curr.height)
            if overlap >= 0.5 * minHeight {
                return nil
            }
        }

        let xClusters = clusterColumnAnchors(vertical.map(\.x), tolerance: 0.012)
        guard xClusters.count >= 2 else { return nil }

        let baseX = xClusters[0]
        var smallestGap: Double?
        for index in 1..<xClusters.count {
            let gap = xClusters[index] - xClusters[index - 1]
            if gap >= 0.015 {
                if let current = smallestGap {
                    smallestGap = min(current, gap)
                } else {
                    smallestGap = gap
                }
            }
        }
        guard let indentUnit = smallestGap, indentUnit <= 0.25 else { return nil }

        var seenBaseLine = false
        var hasIndentedAfterBase = false
        var formatted: [String] = []
        formatted.reserveCapacity(vertical.count)
        for line in vertical {
            let ratio = ((line.x - baseX) / indentUnit).rounded()
            guard ratio.isFinite else { return nil }
            let level = Int(min(12.0, max(0.0, ratio)))
            if level == 0 {
                seenBaseLine = true
            } else if seenBaseLine {
                hasIndentedAfterBase = true
            }
            formatted.append(String(repeating: "    ", count: level) + line.text)
        }
        guard hasIndentedAfterBase else { return nil }
        return formatted.joined(separator: "\n")
    }
}
