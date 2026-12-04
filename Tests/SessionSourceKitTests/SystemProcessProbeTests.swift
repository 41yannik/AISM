import Darwin
import XCTest
@testable import SessionSourceKit

final class SystemProcessProbeTests: XCTestCase {
    func testRepeatedStartTimeAndAncestryQueriesRemainStable() throws {
        let pid = getpid()
        let expectedParent = getppid()
        let startTime = SysctlProcessStartTime()
        let ancestry = SysctlProcessAncestry()
        let expectedStart = try XCTUnwrap(startTime.startTimeMicros(of: pid))

        XCTAssertGreaterThan(expectedStart, 0)
        for _ in 0..<200 {
            XCTAssertEqual(startTime.startTimeMicros(of: pid), expectedStart)
            let tree = ancestry.ancestry(ofPID: pid)
            XCTAssertEqual(tree.first, pid)
            XCTAssertTrue(tree.contains(expectedParent))
        }
    }
}
