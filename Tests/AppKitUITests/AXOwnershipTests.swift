import XCTest
import ApplicationServices
@testable import AppKitUI

/// The panel E2E run may observe a machine where another instance of the same
/// bundle is running. Every element it inspects therefore has to be traced back
/// to the process the harness started, or a green run would be ambiguous
/// evidence presented as exact acceptance.
///
/// The rule is core rule 1 applied to element selection: a PID query that fails
/// means "not mine", never "probably mine".
final class AXOwnershipTests: XCTestCase {

    func testElementOfOwnProcessIsOwned() {
        let element = AXUIElementCreateApplication(getpid())

        XCTAssertTrue(AXOwnership.isOwned(element, by: getpid()))
    }

    func testElementOfAnotherProcessIsNotOwned() {
        let element = AXUIElementCreateApplication(getpid())

        XCTAssertFalse(
            AXOwnership.isOwned(element, by: getpid() + 1),
            "an element must not be claimed by a process that did not create it")
    }

    /// A PID that cannot exist. Whatever the API answers, the verdict is "not
    /// owned": an unreadable answer is not evidence of ownership.
    func testUnreadablePidIsTreatedAsNotOwned() {
        let element = AXUIElementCreateApplication(-1)

        XCTAssertFalse(AXOwnership.isOwned(element, by: getpid()))
        XCTAssertFalse(AXOwnership.isOwned(element, by: -1))
    }

    /// The harness asks this question about a list of running instances, so the
    /// convenience form has to hold the same rule.
    func testOwnedElementsFiltersToTheHarnessProcess() {
        let mine = AXUIElementCreateApplication(getpid())
        let foreign = AXUIElementCreateApplication(getpid() + 1)

        let owned = AXOwnership.owned([mine, foreign], by: getpid())

        XCTAssertEqual(owned.count, 1)
        XCTAssertTrue(AXOwnership.isOwned(owned[0], by: getpid()))
    }

    func testEmptyInputYieldsEmptyOutput() {
        XCTAssertTrue(AXOwnership.owned([], by: getpid()).isEmpty)
    }
}
