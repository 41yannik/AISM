import XCTest
@testable import SessionSourceKit

final class BackgroundTaskHolderProbeTests: XCTestCase {
    private let at = Date(timeIntervalSince1970: 1_800_000_000)
    private let tasksDir = URL(fileURLWithPath: "/private/tmp/claude-501/cwd/session-1/tasks")

    private final class CallCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.lock(); defer { lock.unlock() }; count += 1 }
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    }

    // MARK: - parse

    func testParseOneHolder() {
        let result = LsofBackgroundTaskHolderProbe.parse(
            "p111\nn/private/tmp/claude-501/cwd/session-1/tasks/task-a.output\n",
            directories: [tasksDir])
        XCTAssertEqual(result, ["/private/tmp/claude-501/cwd/session-1/tasks/task-a.output": [111]])
    }

    func testParseShellPlusChildOnSameFile() {
        let result = LsofBackgroundTaskHolderProbe.parse(
            """
            p111
            n/private/tmp/claude-501/cwd/session-1/tasks/task-a.output
            p222
            n/private/tmp/claude-501/cwd/session-1/tasks/task-a.output
            """,
            directories: [tasksDir])
        XCTAssertEqual(result, ["/private/tmp/claude-501/cwd/session-1/tasks/task-a.output": [111, 222]])
    }

    func testParseTwoFiles() {
        let result = LsofBackgroundTaskHolderProbe.parse(
            """
            p111
            n/private/tmp/claude-501/cwd/session-1/tasks/task-a.output
            p222
            n/private/tmp/claude-501/cwd/session-1/tasks/task-b.output
            """,
            directories: [tasksDir])
        XCTAssertEqual(
            result,
            [
                "/private/tmp/claude-501/cwd/session-1/tasks/task-a.output": [111],
                "/private/tmp/claude-501/cwd/session-1/tasks/task-b.output": [222],
            ])
    }

    func testParseIgnoresPathsOutsideGivenDirectories() {
        let result = LsofBackgroundTaskHolderProbe.parse(
            "p111\nn/private/tmp/claude-501/cwd/session-2/tasks/task-a.output\n",
            directories: [tasksDir])
        XCTAssertTrue(result.isEmpty)
    }

    func testParseIgnoresNonOutputFiles() {
        let result = LsofBackgroundTaskHolderProbe.parse(
            "p111\nn/private/tmp/claude-501/cwd/session-1/tasks/task-a.log\n",
            directories: [tasksDir])
        XCTAssertTrue(result.isEmpty)
    }

    func testParseIgnoresNestedSubdirectoryFile() {
        let result = LsofBackgroundTaskHolderProbe.parse(
            "p111\nn/private/tmp/claude-501/cwd/session-1/tasks/sub/task-a.output\n",
            directories: [tasksDir])
        XCTAssertTrue(result.isEmpty)
    }

    func testParseHandlesTmpVersusPrivateTmpForm() {
        let result = LsofBackgroundTaskHolderProbe.parse(
            "p111\nn/private/tmp/claude-501/cwd/session-1/tasks/task-a.output\n",
            directories: [URL(fileURLWithPath: "/tmp/claude-501/cwd/session-1/tasks")])
        XCTAssertEqual(result, ["/private/tmp/claude-501/cwd/session-1/tasks/task-a.output": [111]])
    }

    func testParseIgnoresUnknownLinePrefixes() {
        let result = LsofBackgroundTaskHolderProbe.parse(
            """
            p111
            f5
            n/private/tmp/claude-501/cwd/session-1/tasks/task-a.output
            """,
            directories: [tasksDir])
        XCTAssertEqual(result, ["/private/tmp/claude-501/cwd/session-1/tasks/task-a.output": [111]])
    }

    // MARK: - ownership

    func testOwnershipViaAncestry() {
        let holders = ["/path/tasks/task-a.output": Set<Int32>([222])]
        let count = BackgroundTaskOwnership.ownedHolderCount(
            holders: holders,
            directory: URL(fileURLWithPath: "/path/tasks"),
            sessionPID: 111,
            otherSessionPIDs: [],
            ancestry: { pid in pid == 222 ? [222, 111, 1] : [] })
        XCTAssertEqual(count, 1)
    }

    func testOwnershipViaDirectPID() {
        let holders = ["/path/tasks/task-a.output": Set<Int32>([111])]
        let count = BackgroundTaskOwnership.ownedHolderCount(
            holders: holders,
            directory: URL(fileURLWithPath: "/path/tasks"),
            sessionPID: 111,
            otherSessionPIDs: [],
            ancestry: { _ in [] })
        XCTAssertEqual(count, 1)
    }

    // MARK: PID plus start time (ADR-022 point 2, P1)

    private func ownedWithStartTimes(
        holderPID: Int32, sessionStart: Int64, starts: [Int32: Int64]
    ) -> Int {
        BackgroundTaskOwnership.ownedHolderCount(
            holders: ["/path/tasks/task-a.output": [holderPID]],
            directory: URL(fileURLWithPath: "/path/tasks"),
            sessionPID: 111,
            otherSessionPIDs: [],
            ancestry: { pid in pid == 222 ? [222, 111, 1] : [] },
            sessionStartMicros: sessionStart,
            startTimeMicros: { starts[$0] })
    }

    func testDescendantStartedAfterTheSessionCounts() {
        XCTAssertEqual(
            ownedWithStartTimes(
                holderPID: 222, sessionStart: 1_000, starts: [111: 1_000, 222: 2_000]), 1)
    }

    /// A real descendant cannot predate its ancestor; an older holder means
    /// the ancestry matched through a reused PID.
    func testHolderOlderThanTheSessionDoesNotCount() {
        XCTAssertEqual(
            ownedWithStartTimes(
                holderPID: 222, sessionStart: 1_000, starts: [111: 1_000, 222: 500]), 0)
    }

    func testHolderWithAnUnreadableStartTimeDoesNotCount() {
        XCTAssertEqual(
            ownedWithStartTimes(
                holderPID: 222, sessionStart: 1_000, starts: [111: 1_000]), 0)
    }

    /// The session PID no longer carries the roster-verified start time: it
    /// was reused, so nothing it holds is this session's evidence.
    func testReusedSessionPIDCountsNothing() {
        XCTAssertEqual(
            ownedWithStartTimes(
                holderPID: 111, sessionStart: 1_000, starts: [111: 9_000]), 0)
        XCTAssertEqual(
            ownedWithStartTimes(
                holderPID: 222, sessionStart: 1_000, starts: [222: 2_000]), 0,
            "an unreadable session start time is not a verified identity")
    }

    func testTheSessionItselfAsHolderCountsWhenItsStartMatches() {
        XCTAssertEqual(
            ownedWithStartTimes(
                holderPID: 111, sessionStart: 1_000, starts: [111: 1_000]), 1)
    }

    func testOwnershipUnownedHolderIsIgnored() {
        let holders = ["/path/tasks/task-a.output": Set<Int32>([999])]
        let count = BackgroundTaskOwnership.ownedHolderCount(
            holders: holders,
            directory: URL(fileURLWithPath: "/path/tasks"),
            sessionPID: 111,
            otherSessionPIDs: [],
            ancestry: { _ in [] })
        XCTAssertEqual(count, 0)
    }

    func testOwnershipAmbiguousAcrossTwoSessionsCountsForNobody() {
        let holders = ["/path/tasks/task-a.output": Set<Int32>([111, 333])]
        let count = BackgroundTaskOwnership.ownedHolderCount(
            holders: holders,
            directory: URL(fileURLWithPath: "/path/tasks"),
            sessionPID: 111,
            otherSessionPIDs: [333],
            ancestry: { _ in [] })
        XCTAssertEqual(count, 0)
    }

    func testOwnershipEmptyHoldersYieldsZero() {
        let count = BackgroundTaskOwnership.ownedHolderCount(
            holders: [:],
            directory: URL(fileURLWithPath: "/path/tasks"),
            sessionPID: 111,
            otherSessionPIDs: [],
            ancestry: { _ in [] })
        XCTAssertEqual(count, 0)
    }

    func testOwnershipOnlyCountsFilesInGivenDirectory() {
        let holders = ["/other/tasks/task-a.output": Set<Int32>([111])]
        let count = BackgroundTaskOwnership.ownedHolderCount(
            holders: holders,
            directory: URL(fileURLWithPath: "/path/tasks"),
            sessionPID: 111,
            otherSessionPIDs: [],
            ancestry: { _ in [] })
        XCTAssertEqual(count, 0)
    }

    // MARK: - LsofBackgroundTaskHolderProbe

    func testEmptyDirectoryListReturnsNilWithoutCallingTheRunner() {
        let calls = CallCounter()
        let probe = LsofBackgroundTaskHolderProbe(commandRunner: { _, _, _ in
            calls.increment()
            return "p111\nn/x.output\n"
        })
        XCTAssertNil(probe.holders(ofTaskDirectories: [], now: at))
        XCTAssertEqual(calls.value, 0)
    }

    func testRunnerSuccessParsesHolders() {
        let probe = LsofBackgroundTaskHolderProbe(commandRunner: { _, _, _ in
            "p111\nn/private/tmp/claude-501/cwd/session-1/tasks/task-a.output\n"
        })
        let result = probe.holders(ofTaskDirectories: [tasksDir], now: at)
        XCTAssertEqual(
            result?.holders,
            ["/private/tmp/claude-501/cwd/session-1/tasks/task-a.output": [111]])
        XCTAssertEqual(result?.observedAt, at)
    }

    func testRunnerFailureReturnsNil() {
        let probe = LsofBackgroundTaskHolderProbe(commandRunner: { _, _, _ in nil })
        XCTAssertNil(probe.holders(ofTaskDirectories: [tasksDir], now: at))
    }

    func testRunnerCleanEmptyOutputYieldsEmptyDictionary() {
        let probe = LsofBackgroundTaskHolderProbe(commandRunner: { _, _, _ in "" })
        XCTAssertEqual(probe.holders(ofTaskDirectories: [tasksDir], now: at)?.holders, [:])
    }

    func testCacheHitWithinLifetimeCallsRunnerOnce() {
        let calls = CallCounter()
        let probe = LsofBackgroundTaskHolderProbe(commandRunner: { _, _, _ in
            calls.increment()
            return "p111\nn/private/tmp/claude-501/cwd/session-1/tasks/task-a.output\n"
        })
        _ = probe.holders(ofTaskDirectories: [tasksDir], now: at)
        _ = probe.holders(ofTaskDirectories: [tasksDir], now: at.addingTimeInterval(4))
        XCTAssertEqual(calls.value, 1)
    }

    /// The bug this fixes: a cache hit must report WHEN the holder was
    /// actually seen, not the later moment it happened to be asked again.
    func testCacheHitKeepsTheOriginalObservedAt() {
        let probe = LsofBackgroundTaskHolderProbe(commandRunner: { _, _, _ in
            "p111\nn/private/tmp/claude-501/cwd/session-1/tasks/task-a.output\n"
        })
        _ = probe.holders(ofTaskDirectories: [tasksDir], now: at)
        let hit = probe.holders(ofTaskDirectories: [tasksDir], now: at.addingTimeInterval(4))
        XCTAssertEqual(hit?.observedAt, at, "a cache hit must not be re-stamped with the later ask")
    }

    func testCacheMissAfterLifetimeCallsRunnerAgain() {
        let calls = CallCounter()
        let probe = LsofBackgroundTaskHolderProbe(commandRunner: { _, _, _ in
            calls.increment()
            return "p111\nn/private/tmp/claude-501/cwd/session-1/tasks/task-a.output\n"
        })
        _ = probe.holders(ofTaskDirectories: [tasksDir], now: at)
        _ = probe.holders(ofTaskDirectories: [tasksDir], now: at.addingTimeInterval(5))
        XCTAssertEqual(calls.value, 2)
    }

    func testCacheMissForDifferentDirectoriesCallsRunnerAgain() {
        let calls = CallCounter()
        let probe = LsofBackgroundTaskHolderProbe(commandRunner: { _, _, _ in
            calls.increment()
            return "p111\nn/private/tmp/claude-501/cwd/session-1/tasks/task-a.output\n"
        })
        _ = probe.holders(ofTaskDirectories: [tasksDir], now: at)
        _ = probe.holders(
            ofTaskDirectories: [URL(fileURLWithPath: "/private/tmp/claude-501/cwd/session-2/tasks")],
            now: at.addingTimeInterval(1))
        XCTAssertEqual(calls.value, 2)
    }
}
