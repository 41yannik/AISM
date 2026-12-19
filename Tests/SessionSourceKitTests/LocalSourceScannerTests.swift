import XCTest
import DomainCore
@testable import SessionSourceKit

final class LocalSourceScannerTests: XCTestCase {

    let base = Date(timeIntervalSince1970: 3_000_000)
    let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
    var storageKey: String { key.storageKey }

    private func observed(
        phase: TurnPhase, at offset: TimeInterval = 0, cwd: String = "/repo",
        pid: Int32? = 4242, advancedOffset: TimeInterval? = nil,
        basis: ObservationBasis = .structural,
        backgroundOffset: TimeInterval? = nil,
        backgroundShellOffset: TimeInterval? = nil
    ) -> ObservedSession {
        ObservedSession(
            key: key, pid: pid, processStartTimeMicros: pid.map { _ in 999_000 },
            cwd: cwd, workspaceRoot: nil, startedAt: base,
            phase: phase, phaseAt: base.addingTimeInterval(offset),
            transcriptAdvancedAt: base.addingTimeInterval(advancedOffset ?? offset),
            transcriptSize: 100, basis: basis,
            processTree: pid.map { [$0, 3000] } ?? [],
            backgroundActivityAt: backgroundOffset.map(base.addingTimeInterval),
            backgroundShellObservedAt: backgroundShellOffset.map(base.addingTimeInterval))
    }

    private func diff(
        previous: ObservationLedger = .empty,
        sessions: [ObservedSession],
        rosterReadable: Bool = true,
        knownKeys: Set<String> = [],
        endedKeys: Set<String> = [],
        now: Date? = nil,
        policy: LocalSourcePolicy = .init()
    ) -> LocalSourceScanner.Output {
        LocalSourceScanner.diff(
            previous: previous,
            results: [
                (
                    "claude-code",
                    ScanResult(
                        sessions: sessions,
                        rosterReadable: rosterReadable)
                )
            ],
            knownKeys: knownKeys, endedKeys: endedKeys,
            now: now ?? base.addingTimeInterval(1), policy: policy)
    }

    private func kinds(_ output: LocalSourceScanner.Output) -> [EventKind] {
        output.events.map(\.kind)
    }

    // MARK: Creation

    /// The gap this closes: a session that started before the app, or while it
    /// was down, has no hook evidence at all and used to be invisible.
    func testUnknownSessionIsAnnouncedAndItsPhaseReported() {
        let output = diff(sessions: [observed(phase: .toolRunning)])
        XCTAssertEqual(kinds(output), [.localSessionObserved, .localTurnActive])
        XCTAssertEqual(output.events.first?.source, .localStore)
        XCTAssertEqual(output.events.first?.observedAt, base)
    }

    func testAlreadyKnownSessionIsNotAnnouncedAgain() {
        let output = diff(sessions: [observed(phase: .toolRunning)], knownKeys: [storageKey])
        XCTAssertEqual(kinds(output), [.metadataOnly, .localTurnActive])
        XCTAssertTrue(output.events.first?.eventID.contains(":process:") == true)
    }

    func testDiscoveredProcessMetadataIsIdempotentWithinThePumpLifetime() {
        let first = diff(
            sessions: [observed(phase: .indeterminate)],
            knownKeys: [storageKey])
        let second = diff(
            previous: first.ledger,
            sessions: [observed(phase: .indeterminate)],
            knownKeys: [storageKey])

        XCTAssertEqual(kinds(first), [.metadataOnly])
        XCTAssertTrue(second.events.isEmpty)
    }

    func testHeaderProjectRepairsAKnownSessionWithoutAProcessOrPhaseEvent() {
        let output = diff(
            sessions: [observed(phase: .indeterminate, pid: nil)],
            knownKeys: [storageKey])

        XCTAssertEqual(kinds(output), [.metadataOnly])
        XCTAssertEqual(output.events.first?.observation.cwd, "/repo")
        XCTAssertEqual(output.events.first?.observation.workspaceRoot, "/repo")
    }

    /// A session the user ended stays ended, even if a file still mentions it.
    func testEndedSessionIsNeverResurrected() {
        let output = diff(sessions: [observed(phase: .toolRunning)], endedKeys: [storageKey])
        XCTAssertTrue(output.events.isEmpty)
    }

    // MARK: Phase transitions

    func testPhaseChangeEmitsExactlyOneEvent() {
        var ledger = diff(sessions: [observed(phase: .toolRunning)]).ledger
        let finished = diff(
            previous: ledger, sessions: [observed(phase: .turnFinished, at: 5)],
            knownKeys: [storageKey])
        XCTAssertEqual(kinds(finished), [.localTurnIdle])
        ledger = finished.ledger

        let workingAgain = diff(
            previous: ledger,
            sessions: [observed(phase: .modelCallInFlight, at: 10)],
            knownKeys: [storageKey])
        XCTAssertEqual(kinds(workingAgain), [.localTurnActive])
    }

    func testAnInterruptionIsEmittedOnceAndANewTurnClearsIt() {
        let working = diff(sessions: [observed(phase: .toolRunning)])
        let stopped = diff(
            previous: working.ledger, sessions: [observed(phase: .interrupted, at: 5)],
            knownKeys: [storageKey])
        XCTAssertEqual(kinds(stopped), [.localTurnInterrupted])
        let resumed = diff(
            previous: stopped.ledger, sessions: [observed(phase: .modelCallInFlight, at: 10)],
            knownKeys: [storageKey])
        XCTAssertEqual(kinds(resumed), [.localTurnActive])
    }

    func testSessionLimitIsEmittedAsAnActionableLocalStatus() {
        let output = diff(sessions: [observed(phase: .sessionLimitReached)])
        XCTAssertEqual(kinds(output), [.localSessionObserved, .localTurnLimitReached])

        let resumed = diff(
            previous: output.ledger,
            sessions: [observed(phase: .modelCallInFlight, at: 5)],
            knownKeys: [storageKey])
        XCTAssertEqual(kinds(resumed), [.localTurnActive])
    }

    func testUnchangedPhaseEmitsNothingUntilTheHeartbeatIsDue() {
        let first = diff(sessions: [observed(phase: .toolRunning)])
        let second = diff(
            previous: first.ledger, sessions: [observed(phase: .toolRunning)],
            knownKeys: [storageKey], now: base.addingTimeInterval(10))
        XCTAssertTrue(second.events.isEmpty, "no change means no event and no state write")
    }

    /// The fix for "a long turn goes grey while it is demonstrably working".
    func testStillRunningTurnEmitsAHeartbeatAfterTheInterval() {
        let first = diff(sessions: [observed(phase: .toolRunning)])
        let later = diff(
            previous: first.ledger,
            sessions: [observed(phase: .toolRunning, advancedOffset: 61)],
            knownKeys: [storageKey], now: base.addingTimeInterval(61))
        XCTAssertEqual(kinds(later), [.localHeartbeat])
        XCTAssertEqual(
            later.events.first?.observedAt, base.addingTimeInterval(61),
            "heartbeat carries the transcript's own advance time")
    }

    /// A finished turn that is still on the provider roster must reaffirm its
    /// local evidence. Without this the localArtifact slot ages out after 90 s
    /// and an older terminal hook error can keep painting the row as error.
    /// This refresh is not proof that the bound process is alive.
    func testFinishedTurnStillOnRosterReaffirmsAfterTheInterval() {
        let first = diff(sessions: [observed(phase: .turnFinished)])
        let later = diff(
            previous: first.ledger,
            sessions: [observed(phase: .turnFinished, advancedOffset: 300)],
            knownKeys: [storageKey], now: base.addingTimeInterval(61))
        XCTAssertEqual(kinds(later), [.localTurnIdle])
        XCTAssertEqual(
            later.events.first?.observedAt, base.addingTimeInterval(61),
            "reaffirmation uses scan time so it can outrank expired hooks")
        assertStatusRefreshPreservesKnownProcessLoss(later)
    }

    /// Roster presence alone drives reaffirmation: phaseAt may be far in the
    /// past (quiet finished rollout) while the session stays on the Codex
    /// roster. Scanner re-stamps status at `now`, independently of liveness.
    func testFinishedTurnWithOldPhaseAtStillReaffirmsWhileOnRoster() {
        let first = diff(sessions: [observed(phase: .turnFinished, at: -45 * 60)])
        let later = diff(
            previous: first.ledger,
            sessions: [observed(phase: .turnFinished, at: -45 * 60, advancedOffset: -45 * 60)],
            knownKeys: [storageKey],
            now: base.addingTimeInterval(61))
        XCTAssertEqual(kinds(later), [.localTurnIdle])
        XCTAssertEqual(later.events.first?.observedAt, base.addingTimeInterval(61))
        assertStatusRefreshPreservesKnownProcessLoss(later)
    }

    private func assertStatusRefreshPreservesKnownProcessLoss(
        _ output: LocalSourceScanner.Output, file: StaticString = #filePath, line: UInt = #line
    ) {
        let start = SessionEvent(
            eventID: "fixture-start", schemaVersion: 1,
            source: .hook, observedAt: base.addingTimeInterval(-3600), receivedAt: base,
            observation: SessionObservation(
                key: key, parentPID: 4242,
                processTree: [4242], processStartTimeMicros: 999_000), kind: .sessionStart)
        let missingAt = base.addingTimeInterval(30)
        let missing = SessionEvent(
            eventID: "fixture-missing", schemaVersion: 1,
            source: .system, sensorID: SensorID(kind: .process, instance: "lifecycle"),
            providerVersion: nil, observedAt: missingAt, receivedAt: missingAt,
            observation: SessionObservation(key: key), kind: .processMissing)
        let initial = Reducer.reduce(Reducer.reduce(.empty, start), missing)
        let refreshed = output.events.reduce(initial) { Reducer.reduce($0, $1) }
        let before = initial.sessions[storageKey]
        let after = refreshed.sessions[storageKey]
        XCTAssertEqual(
            after?.evidence.providerStatus?.observedAt, output.events.first?.observedAt,
            "local status remains fresh independently", file: file, line: line)
        XCTAssertEqual(after?.evidence.liveness, before?.evidence.liveness, file: file, line: line)
        XCTAssertEqual(after?.evidence.livenessLedger, before?.evidence.livenessLedger, file: file, line: line)
    }

    func testFinishedTurnDoesNotReaffirmBeforeTheInterval() {
        let first = diff(sessions: [observed(phase: .turnFinished)])
        let later = diff(
            previous: first.ledger,
            sessions: [observed(phase: .turnFinished)],
            knownKeys: [storageKey], now: base.addingTimeInterval(10))
        XCTAssertTrue(later.events.isEmpty)
    }

    /// Still a real invariant: `.indeterminate` means "this scan learned
    /// nothing", which is not a status. The permission wait is deliberately a
    /// phase of its own precisely so it does not have to live in here.
    func testIndeterminatePhaseNeverWritesAStatus() {
        let output = diff(sessions: [observed(phase: .indeterminate)])
        XCTAssertEqual(kinds(output), [.localSessionObserved])
    }

    // MARK: Permission dwell

    /// The whole point of the threshold. Grok resolves 98.95 % of its approvals
    /// in under 500 ms; without this, every one of them would flash "needs you"
    /// at the user for a tick.
    func testAwaitingPermissionBelowDwellEmitsNothing() {
        let output = diff(
            sessions: [observed(phase: .awaitingUserPermission)],
            now: base.addingTimeInterval(2))
        XCTAssertEqual(kinds(output), [.localSessionObserved])
        XCTAssertNil(output.ledger.entries[storageKey]?.awaitingAnnouncedFor)
    }

    func testAwaitingPermissionAboveDwellIsAnnouncedWithTheRequestTime() {
        let output = diff(
            sessions: [observed(phase: .awaitingUserPermission)],
            now: base.addingTimeInterval(3))
        XCTAssertEqual(kinds(output), [.localSessionObserved, .localTurnAwaitingPermission])
        // Stamped with the request, so the panel says "waiting for 3 s".
        XCTAssertEqual(output.events.last?.observedAt, base)
        XCTAssertEqual(output.ledger.entries[storageKey]?.awaitingAnnouncedFor, base)
    }

    func testAwaitingPermissionIsAnnouncedOnlyOncePerRequest() {
        let first = diff(
            sessions: [observed(phase: .awaitingUserPermission)],
            now: base.addingTimeInterval(3))
        let second = diff(
            previous: first.ledger,
            sessions: [observed(phase: .awaitingUserPermission)],
            knownKeys: [storageKey], now: base.addingTimeInterval(4))
        XCTAssertTrue(second.events.isEmpty)
    }

    /// Nobody answering means nothing is written, so without a restatement the
    /// local slot ages out after 90 s and the row falls back to "unclear" while
    /// the prompt is still on screen.
    func testAwaitingPermissionRestatesItselfAfterTheRefreshInterval() {
        let first = diff(
            sessions: [observed(phase: .awaitingUserPermission)],
            now: base.addingTimeInterval(3))
        let later = diff(
            previous: first.ledger,
            sessions: [observed(phase: .awaitingUserPermission)],
            knownKeys: [storageKey], now: base.addingTimeInterval(19))
        XCTAssertEqual(kinds(later), [.localTurnAwaitingPermission])
        // Restated with NOW: this is a freshness claim, not a new request.
        XCTAssertEqual(later.events.first?.observedAt, base.addingTimeInterval(19))
        XCTAssertEqual(later.ledger.entries[storageKey]?.awaitingAnnouncedFor, base)
    }

    /// The case that decides whether the feature works at all in production:
    /// once the prompt is open Grok stops writing, so every later scan arrives
    /// as `.unchanged` and only the carried-forward phase can reach the dwell.
    func testUnchangedFileCarriesTheAwaitingPhaseUntilTheDwellIsReached() {
        let first = diff(
            sessions: [observed(phase: .awaitingUserPermission)],
            now: base.addingTimeInterval(1))
        XCTAssertEqual(kinds(first), [.localSessionObserved], "below dwell")

        let later = diff(
            previous: first.ledger,
            sessions: [observed(phase: .indeterminate, basis: .unchanged)],
            knownKeys: [storageKey], now: base.addingTimeInterval(5))
        XCTAssertEqual(kinds(later), [.localTurnAwaitingPermission])
        XCTAssertEqual(later.events.first?.observedAt, base)
    }

    func testAwaitingIsRetractedByTheNextActivePhase() {
        let first = diff(
            sessions: [observed(phase: .awaitingUserPermission)],
            now: base.addingTimeInterval(3))
        let resumed = diff(
            previous: first.ledger,
            sessions: [observed(phase: .toolRunning, at: 4)],
            knownKeys: [storageKey], now: base.addingTimeInterval(5))
        XCTAssertEqual(kinds(resumed), [.localTurnActive])
        XCTAssertNil(resumed.ledger.entries[storageKey]?.awaitingAnnouncedFor)
    }

    func testASecondRequestIsAnnouncedAgain() {
        let first = diff(
            sessions: [observed(phase: .awaitingUserPermission)],
            now: base.addingTimeInterval(3))
        let resumed = diff(
            previous: first.ledger,
            sessions: [observed(phase: .toolRunning, at: 4)],
            knownKeys: [storageKey], now: base.addingTimeInterval(5))
        let again = diff(
            previous: resumed.ledger,
            sessions: [observed(phase: .awaitingUserPermission, at: 6)],
            knownKeys: [storageKey], now: base.addingTimeInterval(10))
        XCTAssertEqual(kinds(again), [.localTurnAwaitingPermission])
        XCTAssertEqual(again.events.first?.observedAt, base.addingTimeInterval(6))
    }

    /// Two kinds emitted for one session at one instant must not share an ID,
    /// or the store deduplicates two different observations into one.
    func testAwaitingHasItsOwnEventTag() {
        XCTAssertEqual(LocalSourceScanner.tag(for: .localTurnAwaitingPermission), "await")
        XCTAssertNotEqual(
            LocalSourceScanner.tag(for: .localTurnAwaitingPermission),
            LocalSourceScanner.tag(for: .localTurnLimitReached))
    }

    // MARK: Background agent activity

    /// A sub-agent append behind a finished turn is announced with the FILE's
    /// stamp, so the projection can judge its freshness honestly.
    func testBackgroundActivityIsAnnouncedWithItsFileStamp() {
        let output = diff(
            sessions: [observed(phase: .turnFinished, backgroundOffset: 5)],
            now: base.addingTimeInterval(15))
        XCTAssertEqual(
            kinds(output),
            [.localSessionObserved, .localTurnIdle, .localBackgroundActive])
        XCTAssertEqual(output.events.last?.observedAt, base.addingTimeInterval(5))
        XCTAssertEqual(
            output.ledger.entries[storageKey]?.lastBackgroundActivityAt,
            base.addingTimeInterval(5))
    }

    func testUnchangedBackgroundStampIsNotReannounced() {
        let first = diff(sessions: [observed(phase: .turnFinished, backgroundOffset: 5)])
        let second = diff(
            previous: first.ledger,
            sessions: [observed(phase: .turnFinished, backgroundOffset: 5)],
            knownKeys: [storageKey],
            now: base.addingTimeInterval(30))
        XCTAssertFalse(
            kinds(second).contains(.localBackgroundActive),
            "a file that did not move is not new background evidence")
    }

    /// Continuous appends cost one state write per heartbeat interval, and the
    /// stamp emitted when the gate reopens is the newest one seen.
    func testAdvancedBackgroundStampWaitsForTheEmitCadence() {
        let policy = LocalSourcePolicy()
        let first = diff(sessions: [observed(phase: .turnFinished, backgroundOffset: 5)])
        let blocked = diff(
            previous: first.ledger,
            sessions: [observed(phase: .turnFinished, backgroundOffset: 20)],
            knownKeys: [storageKey],
            now: base.addingTimeInterval(30))
        XCTAssertFalse(
            kinds(blocked).contains(.localBackgroundActive),
            "within the cadence the newer stamp waits")
        let dueAt = 1 + policy.heartbeatInterval
        let due = diff(
            previous: blocked.ledger,
            sessions: [observed(phase: .turnFinished, backgroundOffset: 20)],
            knownKeys: [storageKey],
            now: base.addingTimeInterval(dueAt))
        XCTAssertTrue(kinds(due).contains(.localBackgroundActive))
        XCTAssertEqual(
            due.events.last?.observedAt, base.addingTimeInterval(20),
            "the append that arrived while the gate was closed is not lost")
    }

    /// A bogus future stamp left in the ledger by a pre-fix run must not gate
    /// real appends as "older".
    func testBogusFutureLedgerStampIsHealedByTheNextRealAppend() {
        var entry = LedgerEntry(
            lastPhase: .turnFinished, lastPhaseAt: base,
            workspaceRoot: "/repo", lastCwd: "/repo",
            lastFacts: nil, lastHeartbeatAt: base)
        entry.lastBackgroundActivityAt = base.addingTimeInterval(7_200)
        let previous = ObservationLedger(entries: [storageKey: entry])

        let output = diff(
            previous: previous,
            sessions: [observed(phase: .turnFinished, backgroundOffset: 20)],
            knownKeys: [storageKey],
            now: base.addingTimeInterval(90))
        XCTAssertTrue(kinds(output).contains(.localBackgroundActive))
        XCTAssertEqual(
            output.ledger.entries[storageKey]?.lastBackgroundActivityAt,
            base.addingTimeInterval(20))
    }

    func testBackgroundHasItsOwnEventTag() {
        XCTAssertEqual(LocalSourceScanner.tag(for: .localBackgroundActive), "background")
    }

    func testEndedSessionGetsNoBackgroundEvent() {
        let output = diff(
            sessions: [observed(phase: .turnFinished, backgroundOffset: 5)],
            endedKeys: [storageKey])
        XCTAssertTrue(output.events.isEmpty)
    }

    // MARK: Background shell task holders (ADR-022)

    /// A background shell holder (ADR-022) behind a finished turn is
    /// announced exactly like a sub-agent append: stamped with its own time.
    func testShellHolderBehindAFinishedTurnIsAnnouncedWithItsStamp() {
        let output = diff(
            sessions: [observed(phase: .turnFinished, backgroundShellOffset: 5)],
            now: base.addingTimeInterval(15))
        XCTAssertEqual(
            kinds(output),
            [.localSessionObserved, .localTurnIdle, .localBackgroundActive])
        XCTAssertEqual(output.events.last?.observedAt, base.addingTimeInterval(5))
    }

    /// A foreground command also holds its task-output file open while the
    /// turn is active, so the shell stamp must not read as background work
    /// until the turn has actually finished (ADR-022 point 4).
    func testShellHolderDuringAnActiveTurnIsNotAnnounced() {
        let output = diff(sessions: [observed(phase: .toolRunning, backgroundShellOffset: 5)])
        XCTAssertFalse(kinds(output).contains(.localBackgroundActive))
    }

    /// The unchanged-transcript fast path reports `.indeterminate` and relies
    /// on the carried-forward ledger phase; a shell holder must still be
    /// gated by that carried phase, not the raw observation.
    func testShellHolderOnTheUnchangedFastPathIsAnnouncedWhenTheCarriedPhaseIsFinished() {
        let first = diff(sessions: [observed(phase: .turnFinished)])
        let second = diff(
            previous: first.ledger,
            sessions: [observed(phase: .indeterminate, basis: .unchanged, backgroundShellOffset: 20)],
            knownKeys: [storageKey],
            now: base.addingTimeInterval(30))
        XCTAssertTrue(kinds(second).contains(.localBackgroundActive))
        XCTAssertEqual(second.events.last?.observedAt, base.addingTimeInterval(20))
    }

    /// Whichever evidence is newer wins; neither source is preferred by kind.
    func testNewerSubagentStampWinsOverAnOlderShellStamp() {
        let output = diff(
            sessions: [
                observed(
                    phase: .turnFinished, backgroundOffset: 10, backgroundShellOffset: 2)
            ],
            now: base.addingTimeInterval(15))
        XCTAssertEqual(output.events.last?.observedAt, base.addingTimeInterval(10))
    }

    func testNewerShellStampWinsOverAnOlderSubagentStamp() {
        let output = diff(
            sessions: [
                observed(
                    phase: .turnFinished, backgroundOffset: 2, backgroundShellOffset: 10)
            ],
            now: base.addingTimeInterval(15))
        XCTAssertEqual(output.events.last?.observedAt, base.addingTimeInterval(10))
    }

    /// A holder observed BEFORE the turn's own finish stamp may be exactly
    /// the foreground command that just ended (a stale probe cache hit), not
    /// evidence of background work: it must not be announced.
    func testShellStampBeforeTheFinishStampIsNotAnnounced() {
        let output = diff(sessions: [observed(phase: .turnFinished, backgroundShellOffset: -1)])
        XCTAssertFalse(kinds(output).contains(.localBackgroundActive))
    }

    /// A holder observed AFTER the turn's own finish stamp is unambiguous
    /// background evidence and is announced.
    func testShellStampAfterTheFinishStampIsAnnounced() {
        let output = diff(sessions: [observed(phase: .turnFinished, backgroundShellOffset: 1)])
        XCTAssertTrue(kinds(output).contains(.localBackgroundActive))
        XCTAssertEqual(output.events.last?.observedAt, base.addingTimeInterval(1))
    }

    func testEndedSessionGetsNoBackgroundEventFromAShellHolderEither() {
        let output = diff(
            sessions: [observed(phase: .turnFinished, backgroundShellOffset: 5)],
            endedKeys: [storageKey])
        XCTAssertTrue(output.events.isEmpty)
    }

    // MARK: Disappearance

    /// First miss starts grace only; processMissing waits for rosterMissingToStale.
    func testDisappearanceFromAReadableRosterMarksTheProcessMissing() {
        let first = diff(sessions: [observed(phase: .toolRunning)])
        let goneAtStart = diff(
            previous: first.ledger, sessions: [], knownKeys: [storageKey],
            now: base.addingTimeInterval(1))
        XCTAssertTrue(goneAtStart.events.isEmpty, "within grace: no processMissing yet")
        let graceEntry = goneAtStart.ledger.entries[storageKey]
        XCTAssertNotNil(graceEntry, "entry kept during roster-missing grace")
        XCTAssertEqual(graceEntry?.disappearedSince, base.addingTimeInterval(1))

        let pastGrace = diff(
            previous: goneAtStart.ledger, sessions: [], knownKeys: [storageKey],
            now: base.addingTimeInterval(1 + 61))
        XCTAssertEqual(kinds(pastGrace), [.processMissing])
        XCTAssertNil(
            pastGrace.ledger.entries[storageKey],
            "entry dropped after processMissing so re-scans do not spam")
    }

    /// An unreadable roster is not evidence of absence. Reading it as one would
    /// mark every session dead the moment a permission changes.
    func testDisappearanceFromAnUnreadableRosterEmitsNothing() {
        let first = diff(sessions: [observed(phase: .toolRunning)])
        let unreadable = diff(
            previous: first.ledger, sessions: [], rosterReadable: false,
            knownKeys: [storageKey])
        XCTAssertTrue(unreadable.events.isEmpty)
        XCTAssertNotNil(unreadable.ledger.entries[storageKey], "the entry is kept, not forgotten")
    }

    // MARK: Unbound end paths (B7, docs/architecture/b7-unbound-record-end-path.md)

    private let grokKey = SessionKey(provider: "grok", providerSessionID: "g1")

    private func grokObserved(pid: Int32? = nil, at offset: TimeInterval = 0) -> ObservedSession {
        ObservedSession(
            key: grokKey, pid: pid, processStartTimeMicros: pid.map { _ in 999_000 },
            cwd: "/repo", workspaceRoot: nil, startedAt: base,
            phase: .turnFinished, phaseAt: base.addingTimeInterval(offset),
            transcriptAdvancedAt: base.addingTimeInterval(offset),
            transcriptSize: 100, basis: .structural)
    }

    private func diffGrok(
        previous: ObservationLedger = .empty,
        result: ScanResult,
        knownKeys: Set<String>? = nil,
        endedKeys: Set<String> = [],
        identifiedKeys: Set<String> = [],
        now: Date? = nil,
        policy: LocalSourcePolicy = .init()
    ) -> LocalSourceScanner.Output {
        LocalSourceScanner.diff(
            previous: previous, results: [("grok", result)],
            knownKeys: knownKeys ?? [grokKey.storageKey], endedKeys: endedKeys,
            identifiedKeys: identifiedKeys,
            now: now ?? base, policy: policy)
    }

    private var kernelGone: ScanResult {
        ScanResult(sessions: [], rosterReadable: true, processGoneSessions: [grokKey])
    }

    /// A ledger with the unbound Grok key reported missing on kernel evidence
    /// at `base + 61`.
    private func pendingLedger() -> (ledger: ObservationLedger, missingAt: Date) {
        let first = diffGrok(result: ScanResult(sessions: [grokObserved()], rosterReadable: true))
        let gone = diffGrok(previous: first.ledger, result: kernelGone, now: base.addingTimeInterval(1))
        let missingAt = base.addingTimeInterval(62)
        let missing = diffGrok(previous: gone.ledger, result: kernelGone, now: missingAt)
        XCTAssertEqual(kinds(missing), [.processMissing])
        return (missing.ledger, missingAt)
    }

    func testKernelGoneUnboundEntryGetsAPendingEndWithTheMissingEmissionTime() {
        let (ledger, missingAt) = pendingLedger()
        XCTAssertEqual(
            ledger.pendingKernelEnds[grokKey.storageKey],
            PendingKernelEnd(missingEmittedAt: missingAt))
        XCTAssertNil(ledger.entries[grokKey.storageKey], "entry dropped as before")
    }

    func testRosterRemovedUnboundEntryGetsNoPendingEnd() {
        let first = diffGrok(result: ScanResult(sessions: [grokObserved()], rosterReadable: true))
        let removed = ScanResult(sessions: [], rosterReadable: true)
        let gone = diffGrok(previous: first.ledger, result: removed, now: base.addingTimeInterval(1))
        let missing = diffGrok(previous: gone.ledger, result: removed, now: base.addingTimeInterval(62))
        XCTAssertEqual(kinds(missing), [.processMissing])
        XCTAssertTrue(
            missing.ledger.pendingKernelEnds.isEmpty,
            "roster removal is not kernel evidence (C1)")
    }

    func testBoundOrStoreIdentifiedEntryGetsNoPendingEnd() {
        let bound = diffGrok(result: ScanResult(sessions: [grokObserved(pid: 77)], rosterReadable: true))
        let boundGone = diffGrok(previous: bound.ledger, result: kernelGone, now: base.addingTimeInterval(1))
        let boundMissing = diffGrok(
            previous: boundGone.ledger, result: kernelGone,
            now: base.addingTimeInterval(62))
        XCTAssertEqual(kinds(boundMissing), [.processMissing])
        XCTAssertTrue(boundMissing.ledger.pendingKernelEnds.isEmpty)

        let unbound = diffGrok(result: ScanResult(sessions: [grokObserved()], rosterReadable: true))
        let gone = diffGrok(
            previous: unbound.ledger, result: kernelGone,
            identifiedKeys: [grokKey.storageKey], now: base.addingTimeInterval(1))
        let missing = diffGrok(
            previous: gone.ledger, result: kernelGone,
            identifiedKeys: [grokKey.storageKey], now: base.addingTimeInterval(62))
        XCTAssertEqual(kinds(missing), [.processMissing])
        XCTAssertTrue(missing.ledger.pendingKernelEnds.isEmpty, "store identity wins (rule 4)")
    }

    func testPendingEndEmitsEndedByReconciliationStampedWithTheMissingTime() {
        let (ledger, missingAt) = pendingLedger()
        let early = diffGrok(
            previous: ledger, result: kernelGone,
            now: missingAt.addingTimeInterval(299))
        XCTAssertTrue(early.events.isEmpty)
        XCTAssertNotNil(early.ledger.pendingKernelEnds[grokKey.storageKey])

        let due = diffGrok(
            previous: early.ledger, result: kernelGone,
            now: missingAt.addingTimeInterval(300))
        XCTAssertEqual(kinds(due), [.endedByReconciliation])
        let end = due.events[0]
        XCTAssertEqual(end.source, .localStore)
        XCTAssertEqual(end.observedAt, missingAt, "stamped with the missing emission (C2)")
        XCTAssertEqual(end.observation.key, grokKey)
        XCTAssertEqual(
            end.eventID,
            "local:\(grokKey.storageKey):kernelGone:\(Int64(missingAt.timeIntervalSince1970 * 1000))")
        XCTAssertNil(due.ledger.pendingKernelEnds[grokKey.storageKey], "deleted on emission (C3)")
    }

    func testPendingEndFiresEvenAfterGrokRemovesTheDeadEntry() {
        let (ledger, missingAt) = pendingLedger()
        let removed = ScanResult(sessions: [], rosterReadable: true)
        let due = diffGrok(previous: ledger, result: removed, now: missingAt.addingTimeInterval(300))
        XCTAssertEqual(
            kinds(due), [.endedByReconciliation],
            "the kernel evidence was already observed; later roster cleanup does not retract it")
    }

    func testPendingEndWaitsWhileTheRosterIsUnreadable() {
        let (ledger, missingAt) = pendingLedger()
        let unreadable = diffGrok(
            previous: ledger, result: ScanResult(sessions: [], rosterReadable: false),
            now: missingAt.addingTimeInterval(300))
        XCTAssertTrue(unreadable.events.isEmpty)
        XCTAssertNotNil(unreadable.ledger.pendingKernelEnds[grokKey.storageKey])
    }

    func testReappearanceClearsThePendingEnd() {
        let (ledger, missingAt) = pendingLedger()
        let back = diffGrok(
            previous: ledger,
            result: ScanResult(sessions: [grokObserved(at: 100)], rosterReadable: true),
            now: missingAt.addingTimeInterval(100))
        XCTAssertFalse(kinds(back).contains(.endedByReconciliation))
        XCTAssertEqual(kinds(back), [.localTurnIdle], "reappearance refreshes status as before")
        XCTAssertTrue(back.ledger.pendingKernelEnds.isEmpty)
    }

    func testPendingEndIsDroppedForEndedOrForgottenKeys() {
        let (ledger, missingAt) = pendingLedger()
        let ended = diffGrok(
            previous: ledger, result: kernelGone, endedKeys: [grokKey.storageKey],
            now: missingAt.addingTimeInterval(300))
        XCTAssertTrue(ended.events.isEmpty)
        XCTAssertTrue(ended.ledger.pendingKernelEnds.isEmpty)

        let forgotten = diffGrok(
            previous: ledger, result: kernelGone, knownKeys: [],
            now: missingAt.addingTimeInterval(300))
        XCTAssertTrue(forgotten.events.isEmpty)
        XCTAssertTrue(forgotten.ledger.pendingKernelEnds.isEmpty)
    }

    func testUnreadableAuthoritativeRosterMarksAnUnboundEntryStaleOnce() {
        let first = diffGrok(result: ScanResult(sessions: [grokObserved()], rosterReadable: true))
        let unreadable = ScanResult(sessions: [], rosterReadable: false)
        let since = base.addingTimeInterval(1)
        let start = diffGrok(previous: first.ledger, result: unreadable, now: since)
        XCTAssertTrue(start.events.isEmpty, "within grace")
        XCTAssertEqual(start.ledger.unreadableSince["grok"], since)
        XCTAssertNotNil(start.ledger.entries[grokKey.storageKey])

        let marked = diffGrok(previous: start.ledger, result: unreadable, now: since.addingTimeInterval(60))
        XCTAssertEqual(kinds(marked), [.markStale(reason: "recovery")])
        XCTAssertEqual(marked.events[0].observedAt, since, "stamped with unreadableSince (E3)")
        XCTAssertEqual(marked.events[0].source, .localStore)
        XCTAssertEqual(marked.ledger.entries[grokKey.storageKey]?.rosterUnreadableStaleAt, since)
        XCTAssertEqual(marked.ledger.unreadableSince["grok"], since)

        let again = diffGrok(previous: marked.ledger, result: unreadable, now: since.addingTimeInterval(90))
        XCTAssertTrue(again.events.isEmpty, "once, tracked in the ledger")

        let back = diffGrok(
            previous: again.ledger,
            result: ScanResult(sessions: [grokObserved(at: 120)], rosterReadable: true),
            now: since.addingTimeInterval(120))
        XCTAssertEqual(kinds(back), [.localTurnIdle])
        XCTAssertNil(back.ledger.entries[grokKey.storageKey]?.rosterUnreadableStaleAt)
        XCTAssertTrue(back.ledger.unreadableSince.isEmpty)
    }

    /// Once per dark period: dark, a readable scan that omits the key (inside
    /// the roster-missing grace), dark again -> marked again with the new
    /// `unreadableSince`. Safe because the mark is backdated and the reducer
    /// applies it to live records only.
    func testUnreadableRosterMarksAgainAfterAReadableInterlude() {
        let unreadable = ScanResult(sessions: [], rosterReadable: false)
        let readableWithoutKey = ScanResult(sessions: [], rosterReadable: true)
        let first = diffGrok(result: ScanResult(sessions: [grokObserved()], rosterReadable: true))
        let firstDark = base.addingTimeInterval(1)
        let dark = diffGrok(previous: first.ledger, result: unreadable, now: firstDark)
        let marked = diffGrok(previous: dark.ledger, result: unreadable, now: firstDark.addingTimeInterval(60))
        XCTAssertEqual(kinds(marked), [.markStale(reason: "recovery")])

        let interlude = diffGrok(
            previous: marked.ledger, result: readableWithoutKey,
            now: firstDark.addingTimeInterval(90))
        XCTAssertTrue(interlude.events.isEmpty, "inside the roster-missing grace")
        XCTAssertTrue(interlude.ledger.unreadableSince.isEmpty)
        XCTAssertEqual(interlude.ledger.entries[grokKey.storageKey]?.rosterUnreadableStaleAt, firstDark)

        let secondDark = firstDark.addingTimeInterval(120)
        let darkAgain = diffGrok(previous: interlude.ledger, result: unreadable, now: secondDark)
        XCTAssertTrue(darkAgain.events.isEmpty, "new grace")
        XCTAssertEqual(darkAgain.ledger.unreadableSince["grok"], secondDark)
        let markedAgain = diffGrok(
            previous: darkAgain.ledger, result: unreadable,
            now: secondDark.addingTimeInterval(60))
        XCTAssertEqual(kinds(markedAgain), [.markStale(reason: "recovery")])
        XCTAssertEqual(markedAgain.events[0].observedAt, secondDark)
        XCTAssertEqual(markedAgain.ledger.entries[grokKey.storageKey]?.rosterUnreadableStaleAt, secondDark)
    }

    /// Recency-indexed providers are not in `authoritativeRosterProviders`:
    /// an unbound Kimi entry under an unreadable index is byte-for-byte untouched.
    func testUnreadableIndexOfARecencyProviderLeavesUnboundEntriesUntouched() {
        let kimi = SessionKey(provider: "kimi-code", providerSessionID: "k1")
        let session = ObservedSession(
            key: kimi, pid: nil, processStartTimeMicros: nil, cwd: "/repo", workspaceRoot: nil,
            startedAt: base, phase: .turnFinished, phaseAt: base, transcriptAdvancedAt: base,
            transcriptSize: 10, basis: .structural)
        let first = LocalSourceScanner.diff(
            previous: .empty,
            results: [("kimi-code", ScanResult(sessions: [session], rosterReadable: true))],
            knownKeys: [], endedKeys: [], now: base)
        var ledger = first.ledger
        for seconds in stride(from: 30, through: 600, by: 30) {
            let output = LocalSourceScanner.diff(
                previous: ledger,
                results: [("kimi-code", ScanResult(sessions: [], rosterReadable: false))],
                knownKeys: [kimi.storageKey], endedKeys: [], now: base.addingTimeInterval(Double(seconds)))
            XCTAssertTrue(output.events.isEmpty, "t=\(seconds)")
            XCTAssertEqual(output.ledger.entries, first.ledger.entries, "t=\(seconds)")
            XCTAssertTrue(output.ledger.unreadableSince.isEmpty, "no clock for a recency index")
            ledger = output.ledger
        }
    }

    /// A roster that is unreadable because it exceeds the adapter's size cap
    /// is not a loss of the channel (E2).
    func testOversizedRosterDoesNotStartTheUnreadableClock() {
        let first = diffGrok(result: ScanResult(sessions: [grokObserved()], rosterReadable: true))
        let oversized = ScanResult(sessions: [], rosterReadable: false, rosterOversized: true)
        var ledger = first.ledger
        for seconds in stride(from: 1, through: 601, by: 30) {
            let output = diffGrok(previous: ledger, result: oversized, now: base.addingTimeInterval(Double(seconds)))
            XCTAssertTrue(output.events.isEmpty, "t=\(seconds)")
            XCTAssertTrue(output.ledger.unreadableSince.isEmpty, "t=\(seconds)")
            XCTAssertNotNil(output.ledger.entries[grokKey.storageKey])
            ledger = output.ledger
        }
    }

    func testUnreadableRosterSkipsBoundIdentifiedEndedAndForgottenEntries() {
        let unreadable = ScanResult(sessions: [], rosterReadable: false)
        let since = base.addingTimeInterval(1)
        let due = since.addingTimeInterval(60)

        let bound = diffGrok(result: ScanResult(sessions: [grokObserved(pid: 77)], rosterReadable: true))
        let boundStart = diffGrok(previous: bound.ledger, result: unreadable, now: since)
        XCTAssertTrue(diffGrok(previous: boundStart.ledger, result: unreadable, now: due).events.isEmpty)

        let unbound = diffGrok(result: ScanResult(sessions: [grokObserved()], rosterReadable: true))
        let start = diffGrok(previous: unbound.ledger, result: unreadable, now: since)
        XCTAssertTrue(
            diffGrok(
                previous: start.ledger, result: unreadable,
                identifiedKeys: [grokKey.storageKey], now: due
            ).events.isEmpty)
        XCTAssertTrue(
            diffGrok(
                previous: start.ledger, result: unreadable,
                endedKeys: [grokKey.storageKey], now: due
            ).events.isEmpty)
        XCTAssertTrue(
            diffGrok(
                previous: start.ledger, result: unreadable,
                knownKeys: [], now: due
            ).events.isEmpty)
        XCTAssertEqual(
            kinds(diffGrok(previous: start.ledger, result: unreadable, now: due)),
            [.markStale(reason: "recovery")], "control: the plain unbound entry is marked")
    }

    /// Reappearance during grace clears disappearance; no processMissing.
    func testReappearanceDuringRosterGraceCancelsDisappearance() {
        let first = diff(sessions: [observed(phase: .toolRunning)])
        let gone = diff(
            previous: first.ledger, sessions: [], knownKeys: [storageKey],
            now: base.addingTimeInterval(1))
        XCTAssertEqual(
            gone.ledger.entries[storageKey]?.disappearedSince,
            base.addingTimeInterval(1))

        let back = diff(
            previous: gone.ledger,
            sessions: [observed(phase: .toolRunning, at: 30)],
            knownKeys: [storageKey],
            now: base.addingTimeInterval(30))
        XCTAssertFalse(kinds(back).contains(.processMissing))
        XCTAssertNil(
            back.ledger.entries[storageKey]?.disappearedSince,
            "reappearance clears disappearedSince")
        XCTAssertNotNil(back.ledger.entries[storageKey])
    }

    func testProviderDeclaredInternalChildIsRetiredWithoutMissingGrace() {
        let first = diff(sessions: [observed(phase: .turnFinished)])
        let excluded = LocalSourceScanner.diff(
            previous: first.ledger,
            results: [
                (
                    "claude-code",
                    ScanResult(
                        excludedSessions: [key], rosterReadable: true)
                )
            ],
            knownKeys: [storageKey],
            endedKeys: [],
            now: base.addingTimeInterval(2))

        XCTAssertEqual(kinds(excluded), [.endedByReconciliation])
        XCTAssertEqual(excluded.events.first?.observation.key, key)
        XCTAssertNil(excluded.ledger.entries[storageKey])
    }

    func testNeverObservedInternalChildDoesNotCreateAClosedRecord() {
        let excluded = LocalSourceScanner.diff(
            previous: .empty,
            results: [
                (
                    "claude-code",
                    ScanResult(
                        excludedSessions: [key], rosterReadable: true)
                )
            ],
            knownKeys: [],
            endedKeys: [],
            now: base.addingTimeInterval(2))

        XCTAssertTrue(excluded.events.isEmpty)
        XCTAssertTrue(excluded.ledger.entries.isEmpty)
    }

    // MARK: workspaceRoot (FUNC-001)

    /// `cd src` inside a session must not change what the session IS. The
    /// launch directory is frozen; only cwd follows the agent.
    func testWorkspaceRootIsFrozenAtFirstSightWhileCwdFollows() {
        let first = diff(sessions: [observed(phase: .toolRunning, cwd: "/repo")])
        XCTAssertEqual(first.ledger.entries[storageKey]?.workspaceRoot, "/repo")

        let nested = diff(
            previous: first.ledger,
            sessions: [observed(phase: .toolRunning, at: 5, cwd: "/repo/src")],
            knownKeys: [storageKey])
        XCTAssertEqual(nested.ledger.entries[storageKey]?.workspaceRoot, "/repo")
        XCTAssertEqual(nested.ledger.entries[storageKey]?.lastCwd, "/repo/src")
        XCTAssertEqual(nested.events.first?.observation.workspaceRoot, "/repo")
        XCTAssertEqual(nested.events.first?.observation.cwd, "/repo/src")
    }

    func testCwdChangeEmitsMetadataOnly() {
        let first = diff(sessions: [observed(phase: .indeterminate, cwd: "/repo")])
        let moved = diff(
            previous: first.ledger,
            sessions: [observed(phase: .indeterminate, cwd: "/repo/src")],
            knownKeys: [storageKey])
        XCTAssertEqual(kinds(moved), [.metadataOnly])
    }

    // MARK: Identity and determinism

    func testProcessIdentityTravelsSoLifecycleCanReconcile() {
        let output = diff(sessions: [observed(phase: .toolRunning)])
        let observation = output.events.first?.observation
        XCTAssertEqual(observation?.parentPID, 4242)
        XCTAssertEqual(observation?.processStartTimeMicros, 999_000)
    }

    /// Identical inputs must produce byte-identical output, including ids, so
    /// a repeated observation deduplicates instead of writing state again.
    func testDiffIsDeterministic() {
        let a = diff(sessions: [observed(phase: .toolRunning)])
        let b = diff(sessions: [observed(phase: .toolRunning)])
        XCTAssertEqual(a.events.map(\.eventID), b.events.map(\.eventID))
        XCTAssertEqual(a.ledger, b.ledger)
    }

    func testEventIDsAreDerivedFromTheObservation() {
        let output = diff(sessions: [observed(phase: .toolRunning)])
        XCTAssertEqual(
            output.events.last?.eventID,
            "local:\(storageKey):active:\(Int64(base.timeIntervalSince1970 * 1000))")
    }

    func testOutputIsSortedByStorageKey() {
        let other = SessionKey(provider: "claude-code", providerSessionID: "a0")
        let second = ObservedSession(
            key: other, pid: nil, processStartTimeMicros: nil, cwd: "/other",
            workspaceRoot: nil, startedAt: base, phase: .toolRunning, phaseAt: base,
            transcriptAdvancedAt: base, transcriptSize: 1, basis: .structural)
        let output = diff(sessions: [observed(phase: .toolRunning), second])
        let keys = output.events.map(\.observation.key.providerSessionID)
        XCTAssertEqual(keys.first, "a0")
    }

    func testScanIsBoundedBySessionCount() {
        let many = (0..<100).map { index in
            ObservedSession(
                key: SessionKey(
                    provider: "claude-code",
                    providerSessionID: String(format: "s%03d", index)),
                pid: nil, processStartTimeMicros: nil, cwd: "/repo", workspaceRoot: nil,
                startedAt: base, phase: .toolRunning, phaseAt: base,
                transcriptAdvancedAt: base, transcriptSize: 1, basis: .structural)
        }
        let output = diff(sessions: many, policy: LocalSourcePolicy(maxSessionsPerScan: 10))
        XCTAssertEqual(output.diagnostics.observedSessions, 10)
    }

    private func capped(id: String, offset: TimeInterval, phase: TurnPhase = .toolRunning) -> ObservedSession {
        ObservedSession(
            key: SessionKey(provider: "claude-code", providerSessionID: id),
            pid: 4242, processStartTimeMicros: 999_000,
            cwd: "/repo", workspaceRoot: nil, startedAt: base,
            phase: phase, phaseAt: base.addingTimeInterval(offset),
            transcriptAdvancedAt: base.addingTimeInterval(offset),
            transcriptSize: 100, basis: .structural,
            processTree: [4242, 3000], backgroundActivityAt: nil)
    }

    func testClosedSessionsCannotSpendTheOnlyScanSlot() {
        let closed = capped(id: "closed", offset: 10)
        let active = capped(id: "active", offset: 0)
        let output = diff(
            sessions: [closed, active], endedKeys: [closed.key.storageKey],
            policy: LocalSourcePolicy(maxSessionsPerScan: 1))
        XCTAssertEqual(Set(output.events.map(\.observation.key)), [active.key])
        XCTAssertEqual(output.diagnostics.cappedSessions, 0)
    }

    func testDeferredQueueDropsClosedKeysAndClearsAfterOverload() {
        let sessions = [capped(id: "first", offset: 1), capped(id: "other", offset: 0)]
        let blocked = diff(sessions: sessions, policy: LocalSourcePolicy(maxSessionsPerScan: 0))
        XCTAssertTrue(blocked.events.isEmpty)
        XCTAssertEqual(blocked.ledger.deferredKeys.count, 2)
        let ended = sessions[0].key.storageKey
        let next = diff(previous: blocked.ledger, sessions: sessions, endedKeys: [ended])
        XCTAssertTrue(next.ledger.deferredKeys.isEmpty)
        XCTAssertNil(next.ledger.entries[ended])
        let removed = diff(
            previous: next.ledger, sessions: [sessions[1]], endedKeys: [ended],
            now: base.addingTimeInterval(600))
        XCTAssertFalse(removed.events.contains { $0.observation.key == sessions[0].key })
    }

    func testDeferredByProviderDoesNotBecomeMissingOrRefreshStatus() {
        let session = capped(id: "deferred", offset: 0)
        let initial = diff(sessions: [session])
        let key = session.key.storageKey
        var ledger = initial.ledger
        for offset in [100.0, 900.0] {
            let output = LocalSourceScanner.diff(
                previous: ledger,
                results: [("claude-code", ScanResult(deferredSessions: [session.key], rosterReadable: true))],
                knownKeys: [key], endedKeys: [], now: base.addingTimeInterval(offset))
            XCTAssertTrue(output.events.isEmpty)
            XCTAssertEqual(output.ledger.entries[key], initial.ledger.entries[key])
            ledger = output.ledger
        }
    }

    func testWorkingSessionOutranksRecentFinishedTurnAtCapacity() {
        let idle = capped(id: "idle", offset: 1, phase: .turnFinished)
        let active = capped(id: "active", offset: 0)
        let output = diff(sessions: [idle, active], policy: LocalSourcePolicy(maxSessionsPerScan: 1))
        XCTAssertEqual(Set(output.events.map(\.observation.key)), [active.key])
    }

    func testOverflowEventuallyServicesEverySessionWithoutFalseEnds() {
        for count in [1, 5, 15, 32, 64, 100, 250] {
            let sessions = (0..<count).map { capped(id: String($0), offset: Double(-$0)) }
            var ledger = ObservationLedger.empty
            for tick in 0..<14 {
                let output = diff(
                    previous: ledger, sessions: sessions, knownKeys: Set(ledger.entries.keys),
                    now: base.addingTimeInterval(Double(tick)))
                XCTAssertLessThanOrEqual(output.diagnostics.observedSessions, 64)
                XCTAssertFalse(kinds(output).contains(.processMissing))
                ledger = output.ledger
            }
            XCTAssertEqual(ledger.entries.count, count)
        }
    }

    /// The gap this closes: `maxSessionsPerScan` is a display bound, not a
    /// statement about the world. A session that is still on disk and still
    /// running must never be reported as gone just because the cap dropped it,
    /// because `processMissing` is what ends it by reconciliation later.
    func testCappedButStillObservedSessionsAreNotReportedMissing() {
        // "c" sorts last by storage key, so an alphabetical cap drops it.
        let sessions = [
            capped(id: "a", offset: 0),
            capped(id: "b", offset: 1),
            capped(id: "c", offset: 2),
        ]
        let droppedKey = sessions[2].key.storageKey
        // Past the roster-missing grace, so a missing key emits right away.
        let previous = ObservationLedger(entries: [
            droppedKey: LedgerEntry(
                lastPhase: .toolRunning, lastPhaseAt: base, workspaceRoot: nil,
                lastCwd: "/repo", lastFacts: nil, lastHeartbeatAt: base,
                disappearedSince: base.addingTimeInterval(-600))
        ])

        let output = diff(
            previous: previous, sessions: sessions,
            knownKeys: Set(sessions.map(\.key.storageKey)),
            policy: LocalSourcePolicy(maxSessionsPerScan: 2))

        XCTAssertFalse(
            kinds(output).contains(.processMissing),
            "a session dropped by maxSessionsPerScan is still observed")
    }

    /// A session dropped by the cap is neither announced nor missing, so it
    /// falls between the two loops that write the ledger. Its entry must be
    /// carried forward untouched: losing it would replay heartbeats, permission
    /// announcements and background activity once the session re-enters the cap.
    func testCappedSessionsKeepTheirLedgerEntry() throws {
        let sessions = [
            capped(id: "a", offset: 10),
            capped(id: "b", offset: 11),
            capped(id: "c", offset: 0),
        ]
        let droppedKey = sessions[2].key.storageKey  // oldest, so the cap drops it
        let carried = LedgerEntry(
            lastPhase: .awaitingUserPermission, lastPhaseAt: base, workspaceRoot: "/repo",
            lastCwd: "/repo", lastFacts: nil, lastHeartbeatAt: base,
            awaitingAnnouncedFor: base)

        let output = diff(
            previous: ObservationLedger(entries: [droppedKey: carried]),
            sessions: sessions,
            knownKeys: Set(sessions.map(\.key.storageKey)),
            policy: LocalSourcePolicy(maxSessionsPerScan: 2))

        let kept = try XCTUnwrap(
            output.ledger.entries[droppedKey],
            "a capped session must keep its ledger entry")
        XCTAssertEqual(kept.awaitingAnnouncedFor, base)
        XCTAssertEqual(kept.lastHeartbeatAt, base)
        XCTAssertNil(kept.disappearedSince, "it never disappeared, it was capped")
    }

    /// The cap keeps the freshest sessions, not the lexicographically first
    /// ones: a storage key carries no recency, so alphabetical order silently
    /// hides whichever sessions happen to sort late.
    func testScanCapKeepsTheMostRecentlyActiveSessions() {
        let sessions = [
            capped(id: "a", offset: 0),
            capped(id: "b", offset: 1),
            capped(id: "c", offset: 2),
        ]

        let output = diff(
            sessions: sessions,
            policy: LocalSourcePolicy(maxSessionsPerScan: 1))

        XCTAssertEqual(output.diagnostics.observedSessions, 1)
        XCTAssertEqual(output.diagnostics.cappedSessions, 2)
        let announced = output.events
            .filter { $0.kind == .localSessionObserved }
            .map(\.observation.key.providerSessionID)
        XCTAssertEqual(announced, ["c"], "the cap must keep the freshest session")
    }
}

/// A 1 Hz scan must not re-read and re-parse a 64 KB tail every second for a
/// file that has not changed. Skipping it is exact, not an approximation: a
/// file that did not change cannot have a new last line.
final class UnchangedTranscriptTests: XCTestCase {

    let home = URL(fileURLWithPath: "/fake/home")
    let now = Date(timeIntervalSince1970: 8_000_000)
    var fs: FakeFileSystem!

    override func setUp() {
        fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".claude/sessions"))
        fs.addDirectory(home.appendingPathComponent(".claude/projects"))
        fs.addFile(
            home.appendingPathComponent(".claude/sessions/1.json"),
            json: [
                "pid": 1, "sessionId": "s1", "cwd": "/repo", "startedAt": 7_999_000_000.0,
            ])
        fs.addJSONL(
            home.appendingPathComponent(".claude/projects/-repo/s1.jsonl"),
            lines: [
                [
                    "type": "assistant", "timestamp": "2026-07-26T13:00:00.000Z",
                    "message": [
                        "role": "assistant", "stop_reason": "tool_use",
                        "content": [["type": "tool_use"]],
                    ],
                ]
            ])
    }

    private var source: ClaudeCodeLocalSource {
        ClaudeCodeLocalSource(
            home: home, fileSystem: fs.system,
            processStartTime: FakeProcessStartTime(startTimes: [1: 7_999_000_000_000]))
    }

    func testUnchangedTranscriptIsNotReadAgain() throws {
        let first = source.scan(now: now)
        XCTAssertEqual(first.sessions.first?.basis, .structural)
        XCTAssertEqual(first.diagnostics.transcriptsRead, 1)

        let facts = try XCTUnwrap(
            fs.system.attributes(
                home.appendingPathComponent(".claude/projects/-repo/s1.jsonl")))
        let readsBefore = fs.readCalls
        let second = source.scan(now: now, previous: ["claude-code#s1": facts])

        XCTAssertEqual(second.sessions.first?.basis, .unchanged)
        XCTAssertEqual(second.diagnostics.transcriptsRead, 0)
        XCTAssertEqual(fs.readCalls, readsBefore + 1, "only the small roster file was read")
    }

    /// The skipped read must not read as "the turn ended": the differ carries
    /// the previous phase forward.
    func testCarriedForwardPhaseDoesNotLookLikeAFinishedTurn() throws {
        let first = source.scan(now: now)
        let firstDiff = LocalSourceScanner.diff(
            previous: .empty, results: [("claude-code", first)],
            knownKeys: [], endedKeys: [], now: now)
        XCTAssertEqual(firstDiff.events.map(\.kind), [.localSessionObserved, .localTurnActive])

        let facts = try XCTUnwrap(
            fs.system.attributes(
                home.appendingPathComponent(".claude/projects/-repo/s1.jsonl")))
        let second = source.scan(now: now, previous: ["claude-code#s1": facts])
        let secondDiff = LocalSourceScanner.diff(
            previous: firstDiff.ledger, results: [("claude-code", second)],
            knownKeys: ["claude-code#s1"], endedKeys: [], now: now.addingTimeInterval(1))

        XCTAssertTrue(secondDiff.events.isEmpty, "no change means no event")
        XCTAssertEqual(secondDiff.ledger.entries["claude-code#s1"]?.lastPhase, .toolRunning)
    }

    /// A changed file is read again, otherwise the whole thing would be blind.
    func testChangedTranscriptIsReadAgain() throws {
        let stale = FileFacts(size: 1, modifiedAt: now.addingTimeInterval(-600))
        let result = source.scan(now: now, previous: ["claude-code#s1": stale])
        XCTAssertEqual(result.sessions.first?.basis, .structural)
        XCTAssertEqual(result.diagnostics.transcriptsRead, 1)
    }
}

/// Within a turn the phase oscillates between toolRunning and
/// modelCallInFlight every few seconds. Both mean "working", so the differ
/// must not treat the switch as a change: doing so produced an event, a state
/// write, a disk persist and a UI recompute several times per second for a
/// status that never actually changed.
final class ActivePhaseChurnTests: XCTestCase {

    let base = Date(timeIntervalSince1970: 9_000_000)
    let key = SessionKey(provider: "claude-code", providerSessionID: "s1")

    private func observed(_ phase: TurnPhase, at offset: TimeInterval) -> ObservedSession {
        ObservedSession(
            key: key, pid: 1, processStartTimeMicros: 2, cwd: "/repo", workspaceRoot: nil,
            startedAt: base, phase: phase, phaseAt: base.addingTimeInterval(offset),
            transcriptAdvancedAt: base.addingTimeInterval(offset), transcriptSize: 10,
            basis: .structural)
    }

    private func step(_ ledger: ObservationLedger, _ phase: TurnPhase, _ offset: TimeInterval)
        -> LocalSourceScanner.Output
    {
        LocalSourceScanner.diff(
            previous: ledger,
            results: [
                (
                    "claude-code",
                    ScanResult(
                        sessions: [observed(phase, at: offset)],
                        rosterReadable: true)
                )
            ],
            knownKeys: [key.storageKey], endedKeys: [],
            now: base.addingTimeInterval(offset))
    }

    func testOscillatingBetweenTwoActivePhasesEmitsNothingAfterTheFirst() {
        var output = step(.empty, .toolRunning, 0)
        XCTAssertEqual(
            output.events.map(\.kind),
            [.metadataOnly, .localTurnActive])

        // Six switches, the pattern a real turn produces.
        for (index, phase) in [
            TurnPhase.modelCallInFlight, .toolRunning, .modelCallInFlight,
            .toolRunning, .modelCallInFlight, .toolRunning,
        ].enumerated() {
            output = step(output.ledger, phase, TimeInterval(index + 1) * 3)
            XCTAssertTrue(
                output.events.isEmpty,
                "switch \(index) to \(phase) must not emit: still working")
        }
    }

    /// The transitions that DO matter still fire.
    func testLeavingAndReenteringWorkStillEmits() {
        var output = step(.empty, .toolRunning, 0)
        output = step(output.ledger, .turnFinished, 10)
        XCTAssertEqual(output.events.map(\.kind), [.localTurnIdle])
        output = step(output.ledger, .modelCallInFlight, 20)
        XCTAssertEqual(output.events.map(\.kind), [.localTurnActive])
    }

    /// Freshness is still re-confirmed on the heartbeat cadence, not on churn.
    func testHeartbeatStillFiresDuringAnOscillatingTurn() {
        var output = step(.empty, .toolRunning, 0)
        for (index, phase) in [TurnPhase.modelCallInFlight, .toolRunning].enumerated() {
            output = step(output.ledger, phase, TimeInterval(index + 1) * 3)
        }
        output = step(output.ledger, .modelCallInFlight, 61)
        XCTAssertEqual(output.events.map(\.kind), [.localHeartbeat])
    }

    /// P1.6: future-stamped local events (phase, model, background) are clamped
    /// to `now` with `receivedAt == now`, so a later hook Stop or SessionEnd
    /// is never blocked by a future local timestamp.
    func testFutureStampedLocalEventsAreClampedAndNeverBlockLaterHooks() throws {
        let now = base
        let oneHourAhead = now.addingTimeInterval(3_600)
        let model = ModelIdentity(vendorID: "anthropic", modelID: "claude-sonnet-4-5")
        let futureObserved = ObservedSession(
            key: key, pid: 1, processStartTimeMicros: 2, cwd: "/repo", workspaceRoot: "/repo",
            startedAt: oneHourAhead, phase: .toolRunning, phaseAt: oneHourAhead,
            transcriptAdvancedAt: oneHourAhead, transcriptSize: 100, basis: .structural,
            backgroundActivityAt: oneHourAhead,
            modelIdentity: model, modelObservedAt: oneHourAhead)

        let output = LocalSourceScanner.diff(
            previous: .empty,
            results: [("claude-code", ScanResult(sessions: [futureObserved], rosterReadable: true))],
            knownKeys: [], endedKeys: [], now: now)

        XCTAssertFalse(output.events.isEmpty)
        for event in output.events {
            XCTAssertLessThanOrEqual(event.observedAt, now, "\(event.kind)")
            XCTAssertEqual(event.receivedAt, now, "\(event.kind)")
        }

        // Feed the clamped local events into the Reducer, followed by a hook
        // Stop and SessionEnd one second later: the hook must win cleanly.
        var state = MonitorState.empty
        for event in output.events {
            state = Reducer.reduce(state, event)
        }
        let stopAt = now.addingTimeInterval(1)
        state = Reducer.reduce(
            state,
            SessionEvent(
                eventID: "hook-stop", schemaVersion: 2, source: .hook,
                observedAt: stopAt, receivedAt: stopAt,
                observation: SessionObservation(key: key),
                kind: .stop(windowFocused: false)))
        let afterStop = try XCTUnwrap(state.sessions[key.storageKey])
        XCTAssertEqual(
            SessionProjector.project(afterStop, now: stopAt).activity,
            .turnFinished)

        let endAt = now.addingTimeInterval(2)
        state = Reducer.reduce(
            state,
            SessionEvent(
                eventID: "hook-end", schemaVersion: 2, source: .hook,
                observedAt: endAt, receivedAt: endAt,
                observation: SessionObservation(key: key),
                kind: .sessionEnd))
        let afterEnd = try XCTUnwrap(state.sessions[key.storageKey])
        XCTAssertEqual(
            SessionProjector.project(afterEnd, now: endAt).lifecycle,
            .closed)
    }

}
