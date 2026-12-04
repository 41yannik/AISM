import Darwin
import XCTest
@testable import AccessibilityKit

final class HostProcessProbeTests: XCTestCase {
    func testRepeatedStartTimeQueriesRemainStable() throws {
        let pid = getpid()
        let expected = try XCTUnwrap(HostAdapters.startTimeMicros(of: pid))

        XCTAssertGreaterThan(expected, 0)
        for _ in 0..<200 {
            XCTAssertEqual(HostAdapters.startTimeMicros(of: pid), expected)
        }
    }
}
