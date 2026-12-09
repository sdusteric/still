import CoreGraphics
import Testing
@testable import SnapCore

@Suite struct SecretFilterTests {
    @Test(arguments: [
        ("key sk_live_51HxQe2LkS8vA0bC9dEfGh12", "key [hidden]"),
        ("sk_test_4eC39HqLyjWDarjtT1zdp7dc", "[hidden]"),
        ("rk_live_abcDEF1234567890xyz", "[hidden]"),
        ("pk_live_abcDEF1234567890xyz", "[hidden]"),
        ("token ghp_16C7e42F292c6912E7710c838347Ae178B4a", "token [hidden]"),
        ("gho_16C7e42F292c6912E7710c838347Ae178B4a", "[hidden]"),
        ("github_pat_11ABCDEFG0123456789_abcdefghijklmnop", "[hidden]"),
        ("xoxb-123456789012-1234567890123-AbCdEfGhIjKlMnOp", "[hidden]"),
        ("xoxp-123456789012-1234567890123-AbCdEfGhIjKlMnOp", "[hidden]"),
        ("AKIAIOSFODNN7EXAMPLE", "[hidden]"),
        ("ASIAIOSFODNN7EXAMPLE", "[hidden]"),
        ("AIzaSyA1234567890abcdefghijklmnopqrstu", "[hidden]"),
        ("sk-ant-api03-abcdefghijklmnopqrstuvwxyz012345", "[hidden]"),
        ("export KEY=sk-proj-abcdefghij0123456789ABCD", "export KEY=sk-proj-abcdefghij0123456789ABCD".replacingOccurrences(of: "sk-proj-abcdefghij0123456789ABCD", with: "[hidden]")),
        ("Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0In0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U", "Bearer [hidden]"),
        ("Q2FzZSBjbG9zZWQgd2l0aCBubyBhY3Rpb24gbmVlZGVkIGJ5IHVz", "[hidden]"),
        ("secret: aB3dE5fG7hJ9kL1mN2pQ4r", "secret: [hidden]"),
    ])
    func hidesSecret(input: String, expected: String) {
        #expect(SecretFilter.redact([input]) == [expected])
    }

    @Test(arguments: [
        "commit 9fceb02d0ae598e95dc970b74767f19372d61af8",
        "id 123e4567-e89b-12d3-a456-426614174000",
        "internationalization",
        "HistoryWindowController",
        "Stripe error 4402: card declined",
        "截图里的错误信息",
        "https://sdusteric.github.io/app-updates/snap/appcast.xml",
        "ask-me-anything",
        "/Users/alice/Documents/Projects/acme-web-app/packages/ui-kit",
        "git_checkout_feature_branch_2026_12",
        "const handleUserAuthenticationClickV2 = true",
    ])
    func keepsOrdinaryText(input: String) {
        #expect(SecretFilter.redact([input]) == [input])
    }

    @Test func hidesEveryLineOfPrivateKeyBlock() {
        let lines = [
            "Here is the key:", "-----BEGIN OPENSSH PRIVATE KEY-----", "b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQ",
            "AAAAMwAAAAtzc2gtZWQyNTUxOQAAACD", "-----END OPENSSH PRIVATE KEY-----", "done",
        ]
        #expect(SecretFilter.redact(lines) == ["Here is the key:", "[hidden]", "[hidden]", "[hidden]", "[hidden]", "done"])
    }

    @Test func keepsTheRestOfTheLine() {
        #expect(SecretFilter.redact(["use (sk_live_51HxQe2LkS8vA0bC9dEfGh12) here"]) == ["use ([hidden]) here"])
    }

    @Test func secretRangesAndRectsSliceTokenAndCoverKeyBlock() {
        let line = "key sk_live_51HxQe2LkS8vA0bC9dEfGh12 ok"
        let ranges = SecretFilter.secretRanges(in: line)
        #expect(ranges.count == 1)
        #expect(String(line[ranges[0]]) == "sk_live_51HxQe2LkS8vA0bC9dEfGh12")

        let ocr = OCRResult(imageName: "a.png", language: "en-US", lines: [
            OCRResult.Line(text: line, confidence: 0.99, box: [0.1, 0.2, 0.8, 0.05]),
            OCRResult.Line(text: "-----BEGIN OPENSSH PRIVATE KEY-----", confidence: 0.99, box: [0.1, 0.4, 0.6, 0.04]),
            OCRResult.Line(text: "b3BlbnNzaC1rZXktdjEAAAAABG5vbmU", confidence: 0.99, box: [0.1, 0.45, 0.5, 0.04]),
            OCRResult.Line(text: "-----END OPENSSH PRIVATE KEY-----", confidence: 0.99, box: [0.1, 0.5, 0.6, 0.04]),
            OCRResult.Line(text: "nothing secret here", confidence: 0.99, box: [0.0, 0.0, 0.5, 0.04]),
        ])
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 500)
        let rects = SecretFilter.secretRects(in: ocr, imageBounds: bounds, padding: 3)
        #expect(rects.count == 4)
        let tokenRect = rects[0]
        #expect(tokenRect.minX > 150 && tokenRect.maxX < 870)
        #expect(abs(tokenRect.minY - 97) < 0.01 && abs(tokenRect.height - 31) < 0.01)

        #expect(rects.allSatisfy { bounds.contains($0) })
    }

    @Test func unredactedSecretsSkipsAlreadyCoveredBoxes() throws {
        let cgImage = try #require(SyntheticImages.solid(width: 200, height: 100, color: .white))
        var doc = AnnotationDocument(image: cgImage, scale: 1)
        let first = CGRect(x: 10, y: 10, width: 80, height: 20)
        let second = CGRect(x: 10, y: 50, width: 80, height: 20)
        doc.add(.redact(first, style: .blackout))
        let remaining = SecretFilter.unredactedSecrets([first, second], in: doc)
        #expect(remaining == [second])
    }
}
