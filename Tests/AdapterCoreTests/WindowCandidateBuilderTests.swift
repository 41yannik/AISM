import XCTest
import DomainCore
import CorrelationCore
@testable import AdapterCore

final class WindowCandidateBuilderTests: XCTestCase {

    let now = Date(timeIntervalSince1970: 300_000)
    let cursor = HostDescriptor(
        profile: HostCatalog.cursor, bundleID: KnownHosts.cursorBundleID,
        detectedVersion: "0.45.1")

    func facts(
        title: String? = "secret prompt text — my-project",
        workspace: String? = "/Users/dev/repos/my-project",
        pid: Int32 = 500, start: Int64? = 777,
        number: Int = 42, focused: Bool = true
    ) -> RawWindowFacts {
        RawWindowFacts(
            pid: pid, processStartTimeMicros: start,
            windowToken: WindowToken(rawValue: "test:\(number)"),
            title: title, workspacePath: workspace, isFocused: focused)
    }

    func testBuildNormalizesAllFields() {
        let built = WindowCandidateBuilder.build(facts(), host: cursor, now: now)
        let c = built.candidate
        XCTAssertEqual(built.ownerPID, 500)
        XCTAssertEqual(c.fingerprint.hostBundleID, KnownHosts.cursorBundleID)
        XCTAssertEqual(c.fingerprint.windowToken, WindowToken(rawValue: "test:42"))
        XCTAssertEqual(c.fingerprint.capturedAt, now)
        XCTAssertEqual(c.processIdentity, ProcessIdentity(pid: 500, startTimeMicros: 777))
        XCTAssertEqual(c.workspaceRoot, "/Users/dev/repos/my-project")
        XCTAssertEqual(c.cwd, "/Users/dev/repos/my-project")
        XCTAssertEqual(c.projectName, "my-project")
        XCTAssertEqual(c.hostBundleID, KnownHosts.cursorBundleID)
        XCTAssertTrue(c.hasFreshFocus)
        XCTAssertNil(c.sessionID)
    }

    func testRawTitleNeverAppearsInAnyOutputField() {
        // THE privacy boundary: the raw window title is consumed here and dies here.
        let secret = "secret prompt text about credentials"
        let built = WindowCandidateBuilder.build(facts(title: secret), host: cursor, now: now)
        let mirror = Mirror(reflecting: built.candidate)
        for child in mirror.children {
            if let text = child.value as? String {
                XCTAssertFalse(text.contains("secret"), "raw title leaked into \(child.label ?? "?")")
            }
            if let optional = child.value as? String?, let text = optional {
                XCTAssertFalse(text.contains("secret"), "raw title leaked into \(child.label ?? "?")")
            }
        }
        XCTAssertNil(built.candidate.fingerprint.workspaceToken.map { $0.contains("secret") ? $0 : nil } ?? nil)
    }

    func testWorkspaceTokenIsStableHashNotCleartext() {
        let a = WindowCandidateBuilder.build(facts(), host: cursor, now: now)
        let b = WindowCandidateBuilder.build(facts(), host: cursor, now: now)
        let token = a.candidate.fingerprint.workspaceToken
        XCTAssertEqual(token, b.candidate.fingerprint.workspaceToken, "token must be deterministic")
        XCTAssertNotNil(token)
        XCTAssertTrue(token!.hasPrefix("ws:"))
        XCTAssertEqual(token!.count, 3 + 16)
        XCTAssertFalse(token!.contains("my-project"), "token must not contain cleartext path parts")
    }

    func testMissingStartTimeMeansNoProcessIdentity() {
        let built = WindowCandidateBuilder.build(facts(start: nil), host: cursor, now: now)
        XCTAssertNil(built.candidate.processIdentity)
        XCTAssertEqual(built.ownerPID, 500, "ownerPID survives for ancestry matching")
    }

    func testMissingWorkspaceLeavesPathFieldsNil() {
        let built = WindowCandidateBuilder.build(facts(workspace: nil), host: cursor, now: now)
        XCTAssertNil(built.candidate.workspaceRoot)
        XCTAssertNil(built.candidate.cwd)
        XCTAssertNil(built.candidate.projectName)
        XCTAssertNil(built.candidate.fingerprint.workspaceToken)
    }

    // MARK: Ancestry enrichment

    func testEnrichInjectsSessionPidWhenOwnerIsInProcessTree() {
        let built = WindowCandidateBuilder.build(facts(), host: cursor, now: now)
        let sessionProcess = ProcessIdentity(pid: 900, startTimeMicros: 1)
        // The session's ancestor chain contains the window owner (500).
        let enriched = WindowCandidateBuilder.enrich(
            [built], sessionProcess: sessionProcess, sessionProcessTree: [900, 700, 500, 1])
        XCTAssertEqual(enriched.count, 1)
        XCTAssertTrue(
            enriched[0].ancestorPIDs.contains(900),
            "session pid injected so CorrelationPolicy.ancestorMatch fires")
    }

    func testEnrichLeavesUnrelatedCandidatesUntouched() {
        let built = WindowCandidateBuilder.build(facts(pid: 501), host: cursor, now: now)
        let enriched = WindowCandidateBuilder.enrich(
            [built], sessionProcess: ProcessIdentity(pid: 900, startTimeMicros: 1),
            sessionProcessTree: [900, 700, 500, 1])
        XCTAssertFalse(enriched[0].ancestorPIDs.contains(900))
    }

    func testEnrichWithoutSessionProcessAddsNothing() {
        let built = WindowCandidateBuilder.build(facts(), host: cursor, now: now)
        let enriched = WindowCandidateBuilder.enrich(
            [built], sessionProcess: nil, sessionProcessTree: [900, 500])
        XCTAssertTrue(enriched[0].ancestorPIDs.isEmpty)
    }

    func testBuildWiresValidatedTTYAndWindowLocatorTokenOnly() {
        var valid = facts()
        valid.tty = " /dev/ttys004 "
        valid.windowLocatorToken = " vsCodeFamily:0123456789abcdef "
        let builtValid = WindowCandidateBuilder.build(valid, host: cursor, now: now)
        XCTAssertEqual(builtValid.candidate.tty, "/dev/ttys004")
        XCTAssertEqual(builtValid.candidate.windowLocatorToken, "vsCodeFamily:0123456789abcdef")

        var invalid = facts()
        invalid.tty = "/tmp/not-a-tty"
        invalid.windowLocatorToken = "raw title — secret prompt"
        let builtInvalid = WindowCandidateBuilder.build(invalid, host: cursor, now: now)
        XCTAssertNil(builtInvalid.candidate.tty)
        XCTAssertNil(builtInvalid.candidate.windowLocatorToken)
    }
}
