import Foundation
import XCTest

struct EditorCleanupCheck {
    private(set) var started = 0
    private(set) var succeeded = 0
    private(set) var sawAll = false
    private var emptyReads = 0
    private var mostObserved = 0

    mutating func recordStarted() { started += 1 }

    mutating func recordSucceeded() { succeeded += 1 }

    static func owns(_ title: String, marker: String) -> Bool {
        guard !marker.isEmpty else { return false }
        return title.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" })
            .contains { $0 == marker || $0 == marker + "a" || $0 == marker + "b" }
    }

    mutating func finished(windows: Int?, menu: Int?, discoveryExpired: Bool = false) -> Bool {
        // A CLI can exit unsuccessfully after asking its running editor to open a window.
        // Even those attempts have to appear or get the full discovery interval.
        mostObserved = max(mostObserved, windows ?? 0, menu ?? 0)
        if mostObserved >= started { sawAll = true }
        let accountedFor = sawAll || (discoveryExpired && mostObserved >= succeeded)
        guard accountedFor, windows == 0, menu == 0 else {
            emptyReads = 0
            return false
        }
        emptyReads += 1
        return emptyReads >= 2
    }
}

final class EditorCleanupCheckTests: XCTestCase {
    func testEmptyAXCannotHideMenuOnlyWindows() {
        var check = EditorCleanupCheck()
        for _ in 0..<2 {
            check.recordStarted()
            check.recordSucceeded()
        }
        XCTAssertFalse(check.finished(windows: 0, menu: 0))
        XCTAssertFalse(check.finished(windows: 0, menu: 2))
        XCTAssertFalse(check.finished(windows: 0, menu: 1))
        XCTAssertFalse(check.finished(windows: 0, menu: 0))
        XCTAssertFalse(check.finished(windows: 0, menu: nil))
        XCTAssertFalse(check.finished(windows: 0, menu: 0))
        XCTAssertTrue(check.finished(windows: 0, menu: 0))
    }

    func testFailedProcessStartDoesNotAddAnExpectedWindow() {
        var check = EditorCleanupCheck()
        check.recordStarted()
        check.recordSucceeded()
        // A second process could not start, so the first is the only expected window.
        XCTAssertFalse(check.finished(windows: 1, menu: 1))
        XCTAssertTrue(check.sawAll)
        XCTAssertFalse(check.finished(windows: 0, menu: 0))
        XCTAssertTrue(check.finished(windows: 0, menu: 0))
    }

    func testPartialLaunchFailureWaitsForLateWindows() {
        var check = EditorCleanupCheck()
        check.recordStarted()
        check.recordSucceeded()
        check.recordStarted()
        XCTAssertFalse(check.finished(windows: 1, menu: 1))
        XCTAssertFalse(check.finished(windows: 0, menu: 0))
        XCTAssertFalse(check.finished(windows: 1, menu: 1))
        XCTAssertFalse(check.finished(windows: 0, menu: 0))
        XCTAssertFalse(check.finished(windows: 0, menu: 0, discoveryExpired: true))
        XCTAssertFalse(check.finished(windows: 0, menu: nil, discoveryExpired: true))
        XCTAssertFalse(check.finished(windows: 0, menu: 0, discoveryExpired: true))
        XCTAssertTrue(check.finished(windows: 0, menu: 0, discoveryExpired: true))
    }

    func testMissingSecondLaunchRequiresDiscoveryAndReadableLists() {
        var check = EditorCleanupCheck()
        for _ in 0..<2 {
            check.recordStarted()
            check.recordSucceeded()
        }
        XCTAssertFalse(check.finished(windows: 1, menu: 1))
        XCTAssertFalse(check.finished(windows: 0, menu: 0))
        XCTAssertFalse(check.finished(windows: nil, menu: 0, discoveryExpired: true))
        XCTAssertFalse(check.finished(windows: 1, menu: 0, discoveryExpired: true))
        XCTAssertFalse(check.finished(windows: 0, menu: 0, discoveryExpired: true))
        XCTAssertFalse(check.finished(windows: 0, menu: 0, discoveryExpired: true))
    }

    func testOnlyRunFolderOrGeneratedSuffixMatches() {
        let marker = "aismnav1234abcd"
        for suffix in ["", "a", "b"] {
            XCTAssertTrue(EditorCleanupCheck.owns("Welcome — " + marker + suffix, marker: marker))
        }
        for title in ["other" + marker, marker + "2", marker + "ab", "unrelated"] {
            XCTAssertFalse(EditorCleanupCheck.owns(title, marker: marker))
        }
    }
}

final class TerminalHarnessCleanupTests: XCTestCase {
    func testInvalidOwnershipMarksFailBeforeAutomation() {
        let marker = "aism-nav-12345678-9abc-4def-8123-456789abcdef"
        for invalid in ["", "aism-nav-", marker + "x", marker.uppercased(), String(marker.dropFirst())] {
            XCTAssertThrowsError(try TerminalHarnessCleanup.close(marker: invalid)) { error in
                guard case TerminalHarnessCleanup.Failure.invalidMarker = error else {
                    return XCTFail("Expected marker validation to reject the input before automation")
                }
            }
        }
    }

    func testBusyTabMayBecomeIdleWithinRetryBudget() throws {
        var counts = [1, 1, 1, 0]
        var pauses = 0
        try TerminalHarnessCleanup.retryIdleTabs(attempts: 4) { closeIdle in
            XCTAssertTrue(closeIdle)
            return counts.removeFirst()
        } pause: {
            pauses += 1
        }
        XCTAssertTrue(counts.isEmpty)
        XCTAssertEqual(pauses, 3)
    }

    func testTerminalRetryCannotSkipFinalInventoryOrSwallowRepeatedFailures() throws {
        for limit in [-1, 0] {
            var actions: [Bool] = []
            try TerminalHarnessCleanup.retryIdleTabs(attempts: limit) { closeIdle in
                actions.append(closeIdle)
                return 0
            } pause: {
            }
            XCTAssertEqual(actions, [false])
        }
        var calls = 0
        try TerminalHarnessCleanup.retryIdleTabs(attempts: 2) { _ in
            calls += 1
            if calls == 1 { throw TerminalHarnessCleanup.Failure.automationFailed }
            return 0
        } pause: {
        }
        XCTAssertEqual(calls, 2)
        XCTAssertThrowsError(
            try TerminalHarnessCleanup.retryIdleTabs(attempts: 2) { _ in
                throw TerminalHarnessCleanup.Failure.automationFailed
            } pause: {
            })
    }

    func testUnresolvedTabFailsAfterFinalReadOnlyInventory() {
        var actions: [Bool] = []
        XCTAssertThrowsError(
            try TerminalHarnessCleanup.retryIdleTabs(attempts: 3) { closeIdle in
                actions.append(closeIdle)
                return 1
            } pause: {
            }
        ) { error in
            guard case TerminalHarnessCleanup.Failure.unresolvedTabs(1) = error else {
                return XCTFail("Expected unresolved tab failure")
            }
        }
        XCTAssertEqual(actions, [true, true, true, false])
    }
}
