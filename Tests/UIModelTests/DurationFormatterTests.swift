import XCTest
@testable import UIModel

final class DurationFormatterTests: XCTestCase {
    private func at(_ s: TimeInterval) -> Date { Date(timeIntervalSince1970: s) }

    func testSeconds() {
        XCTAssertEqual(DurationFormatter.string(since: at(1000), now: at(1005)), "5s")
    }

    func testMinutes() {
        XCTAssertEqual(DurationFormatter.string(since: at(1000), now: at(1000 + 185)), "3m")
    }

    func testHoursAndMinutes() {
        XCTAssertEqual(DurationFormatter.string(since: at(1000), now: at(1000 + 3600 + 4 * 60)), "1h 4m")
    }

    func testNegativeAndZeroClampToZeroSeconds() {
        XCTAssertEqual(DurationFormatter.string(since: at(1000), now: at(1000)), "0s")
        XCTAssertEqual(DurationFormatter.string(since: at(1000), now: at(990)), "0s")
    }
}
