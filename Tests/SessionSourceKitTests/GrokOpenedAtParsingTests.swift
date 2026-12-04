import XCTest
@testable import SessionSourceKit

/// The roster's `opened_at` as measured on 2026-07-31 carries six fractional
/// digits. `scan()` turns it into `startedAt`, so the real format must parse.
final class GrokOpenedAtParsingTests: XCTestCase {

    func testMeasuredMicrosecondFormatParses() throws {
        let date = try XCTUnwrap(GrokLocalSource.parseOpenedAt("2026-07-31T10:41:28.774761Z"))
        // 2026-07-31T10:41:28Z; sub-second precision may be rounded to milliseconds.
        XCTAssertEqual(date.timeIntervalSince1970, 1_785_494_488.774761, accuracy: 0.001)
    }

    func testMillisecondAndPlainFormatsParse() {
        XCTAssertNotNil(GrokLocalSource.parseOpenedAt("2026-08-03T10:00:00.000Z"))
        XCTAssertNotNil(GrokLocalSource.parseOpenedAt("2026-01-01T00:00:00Z"))
    }
}
