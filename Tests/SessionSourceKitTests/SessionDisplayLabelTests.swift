import XCTest
@testable import SessionSourceKit

final class SessionDisplayLabelTests: XCTestCase {

    func testSanitize_trimsAndAcceptsShortTitle() {
        XCTAssertEqual(SessionDisplayLabelSanitizer.sanitize("  Hello Chat  "), "Hello Chat")
    }

    func testSanitize_rejectsEmptyMultilineAndControls() {
        XCTAssertNil(SessionDisplayLabelSanitizer.sanitize(""))
        XCTAssertNil(SessionDisplayLabelSanitizer.sanitize("   "))
        XCTAssertNil(SessionDisplayLabelSanitizer.sanitize("a\nb"))
        XCTAssertNil(SessionDisplayLabelSanitizer.sanitize("a\u{0007}b"))
    }

    func testSanitize_rejectsOverMax() {
        let long = String(repeating: "x", count: SessionDisplayLabelSanitizer.maxLength + 1)
        XCTAssertNil(SessionDisplayLabelSanitizer.sanitize(long))
        // Multi-scalar graphemes: bound is UTF-16 units, not Character count.
        let emoji = String(repeating: "😀", count: 41)  // each 😀 is 2 UTF-16 units
        XCTAssertEqual(emoji.utf16.count, 82)
        XCTAssertNil(SessionDisplayLabelSanitizer.sanitize(emoji))
    }

    func testSanitize_acceptsExactlyMaxLength() {
        let exact = String(repeating: "x", count: SessionDisplayLabelSanitizer.maxLength)
        XCTAssertEqual(SessionDisplayLabelSanitizer.sanitize(exact), exact)
    }

    func testLabel_equatableAndSourceCases() {
        let at = Date(timeIntervalSince1970: 1_700_000_000)
        let label = SessionDisplayLabel(
            text: "Refactor hover",
            source: .claudeAITitle,
            observedAt: at)
        XCTAssertEqual(label.text, "Refactor hover")
        XCTAssertEqual(label.source, .claudeAITitle)
        XCTAssertEqual(label.observedAt, at)
        XCTAssertEqual(
            label,
            SessionDisplayLabel(
                text: "Refactor hover",
                source: .claudeAITitle,
                observedAt: at))
        XCTAssertNotEqual(label.source, .grokGeneratedTitle)
        XCTAssertNotEqual(label.source, .codexThreadName)
    }
}
