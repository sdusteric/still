import CoreGraphics
import Foundation

/// Hides likely secrets in OCR text before it leaves the history folder (Recall design 7.3). Best
/// effort: an oddly formatted secret can still get through, so the exclude list and the search
/// switch are the backstops.
public enum SecretFilter {
    public static let replacement = "[hidden]"

    static let prefixes = [
        "sk_live_", "sk_test_", "rk_live_", "pk_live_", "ghp_", "gho_", "github_pat_", "xoxb-", "xoxp-",
        "AKIA", "ASIA", "AIza", "sk-ant-",
    ]
    /// Characters that end a token. `=` splits too, so `KEY=secret` keeps its name.
    static let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'`,;:()[]{}<>="))
    static let keyAlphabet = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-+/=")

    public static func redact(_ lines: [String]) -> [String] {
        var inKeyBlock = false
        return lines.map { line in
            if line.contains("-----BEGIN"), line.contains("PRIVATE KEY") { inKeyBlock = true }
            if inKeyBlock {
                if line.contains("-----END") { inKeyBlock = false }
                return replacement
            }
            return redactLine(line)
        }
    }

    public static func secretRanges(in line: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var tokenStart: String.Index?
        func flush(end: String.Index) {
            guard let start = tokenStart else { return }
            if isSecret(String(line[start..<end])) { ranges.append(start..<end) }
            tokenStart = nil
        }
        var index = line.startIndex
        while index < line.endIndex {
            let character = line[index]
            if character.unicodeScalars.allSatisfy(separators.contains) {
                flush(end: index)
            } else if tokenStart == nil {
                tokenStart = index
            }
            index = line.index(after: index)
        }
        flush(end: line.endIndex)
        return ranges
    }

    public static func secretRects(in result: OCRResult, imageBounds: CGRect, padding: Double = 3) -> [CGRect] {
        var rects: [CGRect] = []
        var inKeyBlock = false
        for line in result.lines {
            if line.text.contains("-----BEGIN"), line.text.contains("PRIVATE KEY") { inKeyBlock = true }
            let hideWholeLine = inKeyBlock
            if inKeyBlock, line.text.contains("-----END") { inKeyBlock = false }
            guard line.box.count == 4, line.box[2] > 0, line.box[3] > 0 else { continue }
            let lineRect = CGRect(
                x: imageBounds.minX + line.box[0] * imageBounds.width,
                y: imageBounds.minY + line.box[1] * imageBounds.height,
                width: line.box[2] * imageBounds.width,
                height: line.box[3] * imageBounds.height
            )
            if hideWholeLine {
                let padded = lineRect.insetBy(dx: -padding, dy: -padding).intersection(imageBounds)
                if !padded.isNull, padded.width >= AnnotationItem.minimumSize, padded.height >= AnnotationItem.minimumSize {
                    rects.append(padded)
                }
                continue
            }
            let total = line.text.count
            guard total > 0 else { continue }
            for range in secretRanges(in: line.text) {
                let startOffset = line.text.distance(from: line.text.startIndex, to: range.lowerBound)
                let endOffset = line.text.distance(from: line.text.startIndex, to: range.upperBound)
                let slice = CGRect(
                    x: lineRect.minX + lineRect.width * Double(startOffset) / Double(total),
                    y: lineRect.minY,
                    width: lineRect.width * Double(endOffset - startOffset) / Double(total),
                    height: lineRect.height
                )
                let padded = slice.insetBy(dx: -padding, dy: -padding).intersection(imageBounds)
                if !padded.isNull, padded.width >= AnnotationItem.minimumSize, padded.height >= AnnotationItem.minimumSize {
                    rects.append(padded)
                }
            }
        }
        return rects
    }

    public static func unredactedSecrets(_ rects: [CGRect], in document: AnnotationDocument) -> [CGRect] {
        let redactions = document.items.filter { $0.kind.isRedact }.map(\.box)
        return rects.filter { rect in
            let area = rect.width * rect.height
            guard area > 0 else { return false }
            return !redactions.contains { box in
                let inter = box.intersection(rect)
                return !inter.isNull && (inter.width * inter.height) / area >= 0.7
            }
        }
    }

    static func redactLine(_ line: String) -> String {
        let ranges = secretRanges(in: line)
        guard !ranges.isEmpty else { return line }
        var result = ""
        var cursor = line.startIndex
        for range in ranges {
            result += line[cursor..<range.lowerBound]
            result += replacement
            cursor = range.upperBound
        }
        result += line[cursor..<line.endIndex]
        return result
    }

    static func isSecret(_ token: String) -> Bool {
        guard token.count >= 8 else { return false }
        for prefix in prefixes where token.hasPrefix(prefix) && token.count >= prefix.count + 8 { return true }
        if token.hasPrefix("sk-"), token.count - 3 >= 20 { return true }
        if isJWT(token) { return true }
        guard token.unicodeScalars.allSatisfy(keyAlphabet.contains) else { return false }
        let entropy = shannonEntropy(token)
        if token.count >= 32 { return entropy > 4.0 }
        if token.count >= 20 {
            let hasUpper = token.contains(where: \.isUppercase)
            let hasLower = token.contains(where: \.isLowercase)
            let hasDigit = token.contains(where: \.isNumber)
            return hasUpper && hasLower && hasDigit && entropy > 3.5
        }
        return false
    }

    static func isJWT(_ token: String) -> Bool {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, token.hasPrefix("eyJ") else { return false }
        let alphabet = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        return parts.allSatisfy { !$0.isEmpty && $0.unicodeScalars.allSatisfy(alphabet.contains) }
    }

    static func shannonEntropy(_ text: String) -> Double {
        var counts: [Character: Int] = [:]
        for character in text { counts[character, default: 0] += 1 }
        let total = Double(text.count)
        return counts.values.reduce(0) { sum, count in
            let share = Double(count) / total
            return sum - share * log2(share)
        }
    }
}
