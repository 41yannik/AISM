import XCTest
import DomainCore
@testable import SessionSourceKit

/// End-to-end from scanner observations through the reducer to the
/// projection for the P0 gap rows that start at the source level: Claude Code
/// reports no background completion edge, so evidence that simply stops
/// (holder gone, probe absent or timed out, task root relocated, a sub-agent
/// gone quiet) must leave "completion unverified", never a plain finish.
final class BackgroundCompletionPipelineTests: XCTestCase {

    let base = Date(timeIntervalSince1970: 3_000_000)
    let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
    let policy = ProjectionPolicy()

    private func observed(
        phase: TurnPhase, at offset: TimeInterval, basis: ObservationBasis = .structural,
        backgroundOffset: TimeInterval? = nil, backgroundShellOffset: TimeInterval? = nil
    ) -> ObservedSession {
        ObservedSession(
            key: key, pid: 4242, processStartTimeMicros: 999_000,
            cwd: "/repo", workspaceRoot: nil, startedAt: base,
            phase: phase, phaseAt: base.addingTimeInterval(offset),
            transcriptAdvancedAt: base.addingTimeInterval(offset),
            transcriptSize: 100, basis: basis,
            processTree: [4242, 3000],
            backgroundActivityAt: backgroundOffset.map(base.addingTimeInterval),
            backgroundShellObservedAt: backgroundShellOffset.map(base.addingTimeInterval))
    }

    /// A scan at `now` that sees `session`; the unchanged fast path reports
    /// `.indeterminate` and relies on the ledger's carried phase.
    private struct Scan {
        let now: TimeInterval
        let session: ObservedSession
    }

    private func run(_ scans: [Scan], from start: MonitorState = .empty) -> MonitorState {
        var state = start
        var ledger = ObservationLedger.empty
        for scan in scans {
            let ended = Set(
                state.sessions.compactMap { key, record -> String? in
                    if case .ended = record.evidence.liveness.assessment { return key }
                    return nil
                })
            let output = LocalSourceScanner.diff(
                previous: ledger,
                results: [
                    (
                        "claude-code",
                        ScanResult(
                            sessions: [scan.session],
                            rosterReadable: true)
                    )
                ],
                knownKeys: Set(state.sessions.keys), endedKeys: ended,
                now: base.addingTimeInterval(scan.now), policy: LocalSourcePolicy())
            ledger = output.ledger
            state = output.events.reduce(state) { Reducer.reduce($0, $1) }
        }
        return state
    }

    private func unchanged(
        at now: TimeInterval, shell: TimeInterval? = nil,
        subagent: TimeInterval? = nil
    ) -> Scan {
        Scan(
            now: now,
            session: observed(
                phase: .indeterminate, at: 10, basis: .unchanged,
                backgroundOffset: subagent, backgroundShellOffset: shell))
    }

    private func project(_ state: MonitorState, at offset: TimeInterval) throws -> EffectiveSession {
        SessionProjector.project(
            try XCTUnwrap(state.sessions[key.storageKey]),
            now: base.addingTimeInterval(offset), policy: policy)
    }

    private func assertQualifiedFinish(
        _ state: MonitorState, at offset: TimeInterval,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let session = try project(state, at: offset)
        let now = base.addingTimeInterval(offset)
        XCTAssertFalse(
            SessionSort.isBackgroundActive(session, now: now, policy: policy),
            "the 90 s window is not extended", file: file, line: line)
        XCTAssertTrue(
            SessionSort.isBackgroundCompletionUnverified(session, now: now, policy: policy),
            "evidence that stopped is no proof of completion", file: file, line: line)
        XCTAssertNotEqual(session.activity, .working, file: file, line: line)
    }

    private var finished: Scan {
        Scan(now: 11, session: observed(phase: .turnFinished, at: 10))
    }

    /// The shell holder is seen once, then the output file closes (or the
    /// probe returns nothing, times out, or the task root moved): every one
    /// of those reaches the scanner as "no shell stamp this scan".
    func testHolderSeenThenGoneLeavesCompletionUnverified() throws {
        let state = run([
            finished,
            unchanged(at: 21, shell: 20),
            unchanged(at: 81),
            unchanged(at: 141),
            unchanged(at: 201),
        ])
        XCTAssertEqual(
            state.sessions[key.storageKey]?
                .evidence.metadata.backgroundCompletionUnverifiedAt, base.addingTimeInterval(20))
        try assertQualifiedFinish(state, at: 205)
    }

    /// A sub-agent that appended after the finish and then went quiet for
    /// longer than the window.
    func testQuietSubagentBeyondTheWindowLeavesCompletionUnverified() throws {
        let state = run([
            finished,
            unchanged(at: 21, subagent: 20),
            unchanged(at: 81, subagent: 20),
            unchanged(at: 141, subagent: 20),
        ])
        try assertQualifiedFinish(state, at: 20 + policy.backgroundActiveWindow + 30)
    }

    /// Without any background evidence the finish stays plain: absence of a
    /// probe result alone never invents uncertainty.
    func testNoBackgroundEvidenceKeepsAPlainFinish() throws {
        let state = run([finished, unchanged(at: 81), unchanged(at: 141)])
        let session = try project(state, at: 145)
        XCTAssertNil(session.backgroundCompletionUnverifiedAt)
        XCTAssertFalse(
            SessionSort.isBackgroundCompletionUnverified(
                session, now: base.addingTimeInterval(145), policy: policy))
    }

    /// A new foreground turn after the background evidence retires it.
    func testNewTurnAfterTheBackgroundEvidenceRetiresIt() throws {
        let state = run([
            finished,
            unchanged(at: 21, shell: 20),
            Scan(now: 61, session: observed(phase: .toolRunning, at: 60)),
            Scan(now: 71, session: observed(phase: .turnFinished, at: 70)),
            Scan(now: 131, session: observed(phase: .indeterminate, at: 70, basis: .unchanged)),
        ])
        XCTAssertNil(
            state.sessions[key.storageKey]?
                .evidence.metadata.backgroundCompletionUnverifiedAt)
        XCTAssertFalse(
            SessionSort.isBackgroundCompletionUnverified(
                try project(state, at: 135), now: base.addingTimeInterval(135), policy: policy))
    }
}
