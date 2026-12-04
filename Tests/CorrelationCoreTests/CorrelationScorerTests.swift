import XCTest
import DomainCore
@testable import CorrelationCore

final class CorrelationScorerTests: XCTestCase {

    let base = Date(timeIntervalSince1970: 200_000)
    let key = SessionKey(provider: "claude-code", providerSessionID: "s1")

    func identity(process: ProcessIdentity? = ProcessIdentity(pid: 42, startTimeMicros: 7)) -> SessionIdentity {
        SessionIdentity(key: key, process: process)
    }

    func fingerprint(_ number: Int) -> WindowFingerprint {
        WindowFingerprint(
            hostBundleID: "com.cursor.Cursor",
            windowToken: WindowToken(rawValue: "test:\(number)"),
            workspaceToken: nil, capturedAt: base)
    }

    func candidate(
        number: Int = 1,
        process: ProcessIdentity? = nil,
        ancestors: [Int32] = [],
        workspaceRoot: String? = nil,
        cwd: String? = nil,
        projectName: String? = nil,
        hostBundleID: String = "com.cursor.Cursor",
        freshFocus: Bool = false,
        sessionID: String? = nil
    ) -> WindowCandidate {
        WindowCandidate(
            fingerprint: fingerprint(number), processIdentity: process,
            ancestorPIDs: ancestors, workspaceRoot: workspaceRoot, cwd: cwd,
            projectName: projectName, hostBundleID: hostBundleID,
            hasFreshFocus: freshFocus, sessionID: sessionID)
    }

    func resolve(
        _ candidates: [WindowCandidate], cwd: String? = "/tmp/repo/proj",
        process: ProcessIdentity? = ProcessIdentity(pid: 42, startTimeMicros: 7)
    ) -> WindowResolution {
        CorrelationScorer.resolve(
            CorrelationInput(
                session: identity(process: process), cwd: cwd, tty: nil,
                candidates: candidates, now: base))
    }

    /// Monorepo subfolder: the session runs in `/mono/app` of the window that
    /// has `/mono` open, while another window of the same editor has an
    /// unrelated folder `app` open. Both windows share the editor process
    /// ancestry. The `app` window must never become unique.
    func testMonorepoSubfolderNeverBindsTheSameNamedForeignWindow() {
        let editorProcess: [Int32] = [42]
        let mono = candidate(
            number: 1, ancestors: editorProcess, projectName: "mono",
            hostBundleID: "com.microsoft.VSCode")
        let app = candidate(
            number: 2, ancestors: editorProcess, projectName: "app",
            hostBundleID: "com.microsoft.VSCode")
        var input = CorrelationInput(
            session: identity(), cwd: "/mono/app", tty: nil,
            candidates: [mono, app], now: base)
        input.workspaceRoot = "/mono"
        input.expectedHostBundleIDs = ["com.microsoft.VSCode"]

        let resolution = CorrelationScorer.resolve(input)

        if case .unique(let winner, _, _) = resolution {
            XCTAssertNotEqual(
                winner, app.fingerprint,
                "a subfolder basename must not bind a foreign window")
        }
    }

    /// Without a known workspace root the current directory still names the
    /// project, so the existing Electron name-plus-ancestry binding holds.
    func testWithoutAWorkspaceRootTheCwdStillNamesTheProject() {
        let own = candidate(number: 1, ancestors: [42], projectName: "proj")
        let other = candidate(number: 2, ancestors: [42], projectName: "other")
        guard case .unique(let winner, _, let reasons) = resolve([own, other]) else {
            return XCTFail("expected the named window to bind")
        }
        XCTAssertEqual(winner, own.fingerprint)
        XCTAssertTrue(reasons.contains(.projectNameMatch))
    }

    func testNoCandidatesIsUnbound() {
        XCTAssertEqual(resolve([]), .unbound)
    }

    func testDirectSessionIDMatchIsUnique() {
        let match = candidate(sessionID: "s1")
        guard case .unique(let winner, let score, let reasons) = resolve([match]) else {
            return XCTFail("expected unique")
        }
        XCTAssertEqual(winner, match.fingerprint)
        XCTAssertGreaterThanOrEqual(score, 100)
        XCTAssertTrue(reasons.contains(.sessionIDMatch))
    }

    func testProjectNameAloneIsNeverUnique() {
        // THE core acceptance: two same-named worktrees stay ambiguous, and
        // even a single project-name-only candidate never clears the bar.
        let single = resolve([candidate(number: 1, projectName: "proj")], process: nil)
        if case .unique = single { XCTFail("project name alone must never bind") }

        let twins = resolve(
            [
                candidate(number: 1, projectName: "proj"),
                candidate(number: 2, projectName: "proj"),
            ], process: nil)
        guard case .ambiguous(let ranked) = twins else { return XCTFail("expected ambiguous") }
        XCTAssertEqual(ranked.count, 2)
    }

    func testSoleAncestorWindowCanBindWithoutWorkspaceMetadata() {
        let only = candidate(ancestors: [42], hostBundleID: "com.apple.Terminal")
        var input = CorrelationInput(
            session: identity(), cwd: "/tmp/repo", tty: "/dev/ttys001",
            candidates: [only], now: base)
        input.expectedHostBundleIDs = ["com.apple.Terminal"]

        guard case .unique(_, let score, let reasons) = CorrelationScorer.resolve(input) else {
            return XCTFail("one ancestry-confirmed terminal window is safe")
        }
        XCTAssertEqual(score, 40)
        XCTAssertTrue(reasons.contains(.ancestorMatch))
    }

    func testSoleAncestorUnderAParentDirectoryDoesNotBind() {
        let only = candidate(
            ancestors: [42], workspaceRoot: "/Users/me/repo",
            hostBundleID: "com.apple.Terminal")
        var input = CorrelationInput(
            session: identity(), cwd: "/Users/me", tty: "/dev/ttys001",
            candidates: [only], now: base)
        input.expectedHostBundleIDs = ["com.apple.Terminal"]
        guard case .ambiguous = CorrelationScorer.resolve(input) else {
            return XCTFail("a home directory must not make the one visible window unique")
        }
    }

    func testMultipleAncestorTerminalWindowsRemainAmbiguous() {
        let candidates = [
            candidate(number: 1, ancestors: [42], hostBundleID: "com.apple.Terminal"),
            candidate(number: 2, ancestors: [42], hostBundleID: "com.apple.Terminal"),
        ]
        var input = CorrelationInput(
            session: identity(), cwd: "/tmp/repo", tty: "/dev/ttys001",
            candidates: candidates, now: base)
        input.expectedHostBundleIDs = ["com.apple.Terminal"]
        guard case .ambiguous = CorrelationScorer.resolve(input) else {
            return XCTFail("indistinguishable terminal windows must not navigate")
        }
    }

    func testProcessIdentityPlusCwdBinds() {
        let winner = candidate(
            number: 1,
            process: ProcessIdentity(pid: 42, startTimeMicros: 7),
            cwd: "/tmp/repo/proj")
        let loser = candidate(number: 2, projectName: "proj")
        guard case .unique(let fp, _, let reasons) = resolve([winner, loser]) else {
            return XCTFail("expected unique")
        }
        XCTAssertEqual(fp.windowToken, WindowToken(rawValue: "test:1"))
        XCTAssertTrue(reasons.contains(.processIdentityMatch))
        XCTAssertTrue(reasons.contains(.cwdWorktreeMatch))
    }

    func testContradictingStartTimeDisqualifiesCandidate() {
        // Same PID but different start time is PID reuse: hard negative.
        let reused = candidate(
            number: 1,
            process: ProcessIdentity(pid: 42, startTimeMicros: 999),
            cwd: "/tmp/repo/proj")
        let result = resolve([reused])
        if case .unique = result { XCTFail("PID reuse must disqualify, got unique") }
    }

    func testForeignHostAppIsDisqualified() {
        let foreign = candidate(
            number: 1, process: ProcessIdentity(pid: 42, startTimeMicros: 7),
            cwd: "/tmp/repo/proj", hostBundleID: "com.apple.Terminal")
        // The input's candidates all claim cursor sessions; a candidate whose
        // own host bundle differs from its fingerprint's is inconsistent.
        // Disqualification is asserted via: without any valid candidate -> unbound.
        var input = CorrelationInput(
            session: identity(), cwd: "/tmp/repo/proj", tty: nil,
            candidates: [foreign], now: base)
        input.expectedHostBundleIDs = ["com.cursor.Cursor"]
        XCTAssertEqual(CorrelationScorer.resolve(input), .unbound)
    }

    func testCloseScoresAreAmbiguousNotUnique() {
        // Two candidates both matching workspace root: identical scores, no lead.
        let a = candidate(number: 1, workspaceRoot: "/tmp/repo")
        let b = candidate(number: 2, workspaceRoot: "/tmp/repo")
        var input = CorrelationInput(
            session: identity(process: nil), cwd: "/tmp/repo/proj",
            tty: nil, candidates: [a, b], now: base)
        input.workspaceRoot = "/tmp/repo"
        guard case .ambiguous = CorrelationScorer.resolve(input) else {
            return XCTFail("equal scores must be ambiguous")
        }
    }

    func testEquivalentWorkspacePathsAreNormalizedBeforeHardNegativeAndScoring() {
        let match = candidate(
            process: ProcessIdentity(pid: 42, startTimeMicros: 7),
            workspaceRoot: "/tmp/repo/proj"
        )
        var input = CorrelationInput(
            session: identity(), cwd: nil, tty: nil,
            candidates: [match], now: base
        )
        input.workspaceRoot = "/tmp/repo/proj/."

        guard case .unique(_, _, let reasons) = CorrelationScorer.resolve(input) else {
            return XCTFail("equivalent standardized paths must not be disqualified")
        }
        XCTAssertTrue(reasons.contains(.workspaceRootMatch))
        XCTAssertTrue(reasons.contains(.processIdentityMatch))
    }

    func testNestedWorkspacePathsAreNotHardNegative() {
        let match = candidate(
            process: ProcessIdentity(pid: 42, startTimeMicros: 7),
            workspaceRoot: "/tmp/repo"
        )
        var input = CorrelationInput(
            session: identity(), cwd: "/tmp/repo/Sources/App", tty: nil,
            candidates: [match], now: base
        )
        input.workspaceRoot = "/tmp/repo/Sources"

        guard case .unique(_, _, let reasons) = CorrelationScorer.resolve(input) else {
            return XCTFail("nested paths must not disqualify a direct process match")
        }
        XCTAssertTrue(reasons.contains(.processIdentityMatch))
    }

    /// "/" is a prefix of every absolute path. If it counted as a container,
    /// a window from an unrelated repository would survive the hard negative.
    func testFilesystemRootNeverSatisfiesTheWorkspaceHardNegative() {
        let foreign = candidate(workspaceRoot: "/", projectName: "proj")
        var input = CorrelationInput(
            session: identity(process: nil), cwd: "/tmp/repo/proj", tty: nil,
            candidates: [foreign], now: base
        )
        input.workspaceRoot = "/tmp/repo/proj"
        XCTAssertEqual(
            CorrelationScorer.resolve(input), .unbound,
            "a \"/\" candidate must be disqualified, not kept as a match")

        var reversed = input
        reversed.workspaceRoot = "/"
        reversed.candidates = [candidate(workspaceRoot: "/tmp/other/repo", projectName: "proj")]
        XCTAssertEqual(
            CorrelationScorer.resolve(reversed), .unbound,
            "a \"/\" session root must not make every candidate overlap")
    }

    func testDeterministicOrderingOfRankedCandidates() {
        let a = candidate(number: 2, projectName: "proj")
        let b = candidate(number: 1, projectName: "proj")
        guard case .ambiguous(let ranked) = resolve([a, b], process: nil) else {
            return XCTFail("expected ambiguous")
        }
        // Equal scores order by opaque token for deterministic output.
        XCTAssertEqual(ranked.map { $0.fingerprint.windowToken.rawValue }, ["test:1", "test:2"])
    }
}
