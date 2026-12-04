import XCTest
@testable import UIModel
import DomainCore

/// The board's window column costs a libproc call per PID in a session's
/// process tree, and the panel projects rows once a second. These pin that the
/// cost is paid on change, not on every tick.
final class HostWindowLabelCacheTests: XCTestCase {

    private func session(
        _ id: String,
        hostProgram: String? = nil,
        tty: String? = nil,
        processTree: [Int32] = []
    ) -> EffectiveSession {
        let stamp = Date(timeIntervalSince1970: 1_000)
        return EffectiveSession(
            key: SessionKey(provider: "claude-code", providerSessionID: id),
            cwd: "/tmp/project",
            workspaceRoot: nil,
            tty: tty,
            parentPID: nil,
            processTree: processTree,
            activity: .working,
            attention: .seen,
            confidence: .exact,
            lifecycle: .live,
            activityChangedAt: stamp,
            lastObservedAt: stamp,
            closedAt: nil,
            startedAt: stamp,
            hostProgram: hostProgram)
    }

    func testSecondCallWithUnchangedInputsIsAHit() {
        let cache = HostWindowLabelCache()
        let sessions = [session("a", hostProgram: "vsCodeFamily")]

        let first = cache.labels(for: sessions)
        let second = cache.labels(for: sessions)

        XCTAssertEqual(first, second)
        XCTAssertEqual(first["claude-code#a"], "VS Code")
        XCTAssertEqual(cache.misses, 1)
        XCTAssertEqual(cache.hits, 1)
    }

    /// A session that moves to another host must not keep the old label just
    /// because its key is unchanged.
    func testChangedHostProgramForcesReresolution() {
        let cache = HostWindowLabelCache()
        _ = cache.labels(for: [session("a", hostProgram: "vsCodeFamily")])

        let labels = cache.labels(for: [session("a", hostProgram: "appleTerminal")])

        XCTAssertEqual(labels["claude-code#a"], "Terminal")
        XCTAssertEqual(cache.misses, 2)
        XCTAssertEqual(cache.hits, 0)
    }

    func testChangedProcessTreeForcesReresolution() {
        let cache = HostWindowLabelCache()
        _ = cache.labels(for: [session("a", processTree: [1, 2])])

        _ = cache.labels(for: [session("a", processTree: [1, 2, 3])])

        XCTAssertEqual(cache.misses, 2)
        XCTAssertEqual(cache.hits, 0)
    }

    func testChangedTTYForcesReresolution() {
        let cache = HostWindowLabelCache()
        let first = cache.labels(for: [session("a", tty: "/dev/ttys001")])
        let second = cache.labels(for: [session("a", tty: "/dev/ttys002")])

        XCTAssertEqual(first["claude-code#a"], "Terminal · ttys001")
        XCTAssertEqual(second["claude-code#a"], "Terminal · ttys002")
        XCTAssertEqual(cache.misses, 2)
    }

    /// Sessions come and go all day. A memo that only ever grew would be a slow
    /// leak nobody looks at.
    func testSessionsThatDisappearAreForgotten() {
        let cache = HostWindowLabelCache()
        _ = cache.labels(for: [
            session("a", hostProgram: "vsCodeFamily"),
            session("b", hostProgram: "appleTerminal"),
        ])
        _ = cache.labels(for: [session("a", hostProgram: "vsCodeFamily")])

        // "b" is gone from the memo, so its return costs a miss again.
        _ = cache.labels(for: [
            session("a", hostProgram: "vsCodeFamily"),
            session("b", hostProgram: "appleTerminal"),
        ])

        XCTAssertEqual(cache.misses, 3, "b must have been resolved twice")
        XCTAssertEqual(cache.hits, 2, "a must have been a hit both later times")
    }

    /// Unknown PIDs resolve to nothing, and nothing is what the column shows.
    /// The dash must not be mistaken for a hostname.
    func testUnknownProcessTreeYieldsTheDash() {
        let cache = HostWindowLabelCache()
        let labels = cache.labels(for: [session("a", processTree: [999_999])])
        XCTAssertEqual(labels["claude-code#a"], "—")
    }

    func testEmptyInputClearsTheMemoAndReportsNoLabels() {
        let cache = HostWindowLabelCache()
        _ = cache.labels(for: [session("a", hostProgram: "vsCodeFamily")])

        XCTAssertTrue(cache.labels(for: []).isEmpty)

        _ = cache.labels(for: [session("a", hostProgram: "vsCodeFamily")])
        XCTAssertEqual(cache.hits, 0)
        XCTAssertEqual(cache.misses, 2)
    }
}
