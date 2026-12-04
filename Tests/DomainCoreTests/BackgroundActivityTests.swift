import XCTest
@testable import DomainCore

/// The "Hintergrundarbeit" evidence path: a sub-agent transcript append
/// behind a finished main turn (issue B1 in the 2026-08-15 register).
///
/// Every test states the user-visible claim: a finished session with running
/// background agents must not present as a plain, completed "fertig".
final class BackgroundActivityTests: XCTestCase {

    let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
    let base = Date(timeIntervalSince1970: 4_000_000)
    let policy = ProjectionPolicy()

    private func event(
        _ kind: EventKind, source: EventSource, offset: TimeInterval,
        receivedOffset: TimeInterval? = nil,
        id: String = UUID().uuidString
    ) -> SessionEvent {
        SessionEvent(
            eventID: id, schemaVersion: 1, source: source,
            observedAt: base.addingTimeInterval(offset),
            receivedAt: base.addingTimeInterval(receivedOffset ?? offset),
            observation: SessionObservation(key: key, cwd: "/repo"), kind: kind)
    }

    private func apply(_ events: [SessionEvent]) -> MonitorState {
        events.reduce(MonitorState.empty) { Reducer.reduce($0, $1) }
    }

    private func record(_ state: MonitorState) -> SessionRecordV2? {
        state.sessions[key.storageKey]
    }

    private func projected(_ state: MonitorState, at offset: TimeInterval) -> EffectiveSession? {
        record(state).map { SessionProjector.project($0, now: base.addingTimeInterval(offset)) }
    }

    private func projectedLegacy(
        _ state: MonitorState, at offset: TimeInterval
    ) -> EffectiveSession? {
        record(state).map {
            SessionProjector.projectLegacy($0, now: base.addingTimeInterval(offset))
        }
    }

    private func finishedWithBackground(atOffset backgroundOffset: TimeInterval) -> MonitorState {
        apply([
            event(.localSessionObserved, source: .localStore, offset: 0),
            event(.localTurnIdle, source: .localStore, offset: 10),
            event(.localBackgroundActive, source: .localStore, offset: backgroundOffset),
        ])
    }

    // MARK: Reducer

    func testBackgroundEventWritesMetadataOnly() {
        let state = finishedWithBackground(atOffset: 20)
        let stored = record(state)
        XCTAssertEqual(
            stored?.evidence.metadata.backgroundActivityAt,
            base.addingTimeInterval(20))
        XCTAssertEqual(
            stored?.evidence.providerStatus?.activity, .turnFinished,
            "the main turn's claim must stay untouched")
        XCTAssertNil(
            stored?.evidence.attention,
            "background evidence never raises or clears a badge")
    }

    func testOlderBackgroundStampNeverRegressesANewerOne() {
        var state = finishedWithBackground(atOffset: 20)
        // An older mtime delivered late: observedAt is the file's stamp,
        // receivedAt is its real arrival time.
        state = Reducer.reduce(
            state,
            event(
                .localBackgroundActive,
                source: .localStore,
                offset: 5, receivedOffset: 25))
        XCTAssertEqual(
            record(state)?.evidence.metadata.backgroundActivityAt,
            base.addingTimeInterval(20))
    }

    func testEndedSessionIsNeverRevivedByBackgroundActivity() {
        var state = apply([
            event(.localSessionObserved, source: .localStore, offset: 0),
            event(.sessionEnd, source: .hook, offset: 10),
        ])
        state = Reducer.reduce(
            state,
            event(
                .localBackgroundActive,
                source: .localStore, offset: 20))
        XCTAssertNil(record(state)?.evidence.metadata.backgroundActivityAt)
        if case .ended = record(state)!.evidence.liveness.assessment {
        } else {
            XCTFail("a stray sub-agent file write must not resurrect an ended session")
        }
    }

    /// Review finding 2026-08-15: a file mtime is weaker evidence than the
    /// process probe that raised a stale suspicion, so it must not revive it.
    func testStaleSuspicionIsNotRevivedByBackgroundActivity() throws {
        var state = apply([
            event(.localSessionObserved, source: .localStore, offset: 0),
            event(.localTurnIdle, source: .localStore, offset: 10),
            event(.processMissing, source: .system, offset: 20),
        ])
        state = Reducer.reduce(
            state,
            event(
                .localBackgroundActive,
                source: .localStore, offset: 30))
        let session = try XCTUnwrap(projected(state, at: 35))
        XCTAssertEqual(
            session.lifecycle, .stale,
            "a sub-agent mtime must not override the process probe")
        XCTAssertFalse(
            SessionSort.isBackgroundActive(
                session, now: base.addingTimeInterval(35), policy: policy))
    }

    /// A stamp beyond the arrival clock is a bogus filesystem time, not
    /// evidence about the present.
    func testFutureDatedStampIsRejectedByTheReducer() {
        var state = apply([
            event(.localSessionObserved, source: .localStore, offset: 0),
            event(.localTurnIdle, source: .localStore, offset: 10),
        ])
        state = Reducer.reduce(
            state,
            event(
                .localBackgroundActive,
                source: .localStore,
                offset: 3_600, receivedOffset: 20))
        XCTAssertNil(record(state)?.evidence.metadata.backgroundActivityAt)
    }

    /// A persisted bogus future stamp (pre-fix run, restored file) must not
    /// gate real appends as "older" until the wall clock catches up.
    func testBogusStoredFutureStampIsHealedByTheNextRealAppend() {
        var state = apply([
            event(.localSessionObserved, source: .localStore, offset: 0),
            event(.localTurnIdle, source: .localStore, offset: 10),
        ])
        state.sessions[key.storageKey]?.evidence.metadata.backgroundActivityAt =
            base.addingTimeInterval(7_200)
        state = Reducer.reduce(
            state,
            event(
                .localBackgroundActive,
                source: .localStore, offset: 30))
        XCTAssertEqual(
            record(state)?.evidence.metadata.backgroundActivityAt,
            base.addingTimeInterval(30))
    }

    func testFutureStampInStateNeverProjectsAsBackgroundActive() throws {
        var state = finishedWithBackground(atOffset: 20)
        state.sessions[key.storageKey]?.evidence.metadata.backgroundActivityAt =
            base.addingTimeInterval(3_600)
        let session = try XCTUnwrap(projected(state, at: 30))
        XCTAssertFalse(
            SessionSort.isBackgroundActive(
                session, now: base.addingTimeInterval(30), policy: policy),
            "an upper bound alone would hold the claim active until the bogus date")
    }

    // MARK: Projection predicate

    func testFreshBackgroundAppendPresentsAsBackgroundActive() throws {
        let state = finishedWithBackground(atOffset: 20)
        let session = try XCTUnwrap(projected(state, at: 30))
        XCTAssertEqual(session.backgroundActivityAt, base.addingTimeInterval(20))
        XCTAssertTrue(
            SessionSort.isBackgroundActive(
                session, now: base.addingTimeInterval(30), policy: policy))
        XCTAssertEqual(
            session.activity, .turnFinished,
            "presentation state, not a stored activity")
    }

    func testLegacyProjectionCarriesTheSameEvidence() throws {
        let state = finishedWithBackground(atOffset: 20)
        let session = try XCTUnwrap(projectedLegacy(state, at: 30))
        XCTAssertTrue(
            SessionSort.isBackgroundActive(
                session, now: base.addingTimeInterval(30), policy: policy))
    }

    func testBackgroundStateDecaysAfterTheWindow() throws {
        let state = finishedWithBackground(atOffset: 20)
        let past = 20 + policy.backgroundActiveWindow + 1
        let session = try XCTUnwrap(projected(state, at: past))
        XCTAssertFalse(
            SessionSort.isBackgroundActive(
                session, now: base.addingTimeInterval(past), policy: policy),
            "no append for a full window means the claim must fall back to fertig")
    }

    func testWorkingSessionIsNeverRelabelledByBackgroundNoise() throws {
        var state = finishedWithBackground(atOffset: 20)
        state = Reducer.reduce(
            state,
            event(
                .localTurnActive,
                source: .localStore, offset: 25))
        let session = try XCTUnwrap(projected(state, at: 30))
        XCTAssertEqual(session.activity, .working)
        XCTAssertFalse(
            SessionSort.isBackgroundActive(
                session, now: base.addingTimeInterval(30), policy: policy))
    }

    func testStaleSessionKeepsItsUncertaintyExit() throws {
        var state = finishedWithBackground(atOffset: 20)
        state = Reducer.reduce(state, event(.processMissing, source: .system, offset: 25))
        let session = try XCTUnwrap(projected(state, at: 30))
        XCTAssertFalse(
            SessionSort.isBackgroundActive(
                session, now: base.addingTimeInterval(30), policy: policy),
            "stale must never look confidently busy")
        XCTAssertEqual(
            StatusSymbol.symbol(
                for: session,
                now: base.addingTimeInterval(30),
                policy: policy), "⚪?")
    }

    // MARK: Wake-up turn tail (plan T1)

    /// Claude Code takes a short wake-up turn when a background command ends.
    /// The stamp from before that turn must not keep "Hintergrundarbeit" after
    /// the turn finishes.
    func testStampFromBeforeAWakeUpTurnDoesNotOutliveIt() throws {
        var state = finishedWithBackground(atOffset: 20)
        state = Reducer.reduce(state, event(.localTurnActive, source: .localStore, offset: 30))
        state = Reducer.reduce(state, event(.localTurnIdle, source: .localStore, offset: 36))
        XCTAssertNil(record(state)?.evidence.metadata.backgroundActivityAt)
        let session = try XCTUnwrap(projected(state, at: 40))
        XCTAssertEqual(session.activity, .turnFinished)
        XCTAssertFalse(
            SessionSort.isBackgroundActive(
                session, now: base.addingTimeInterval(40), policy: policy),
            "the stamp is 20 s old, inside the 90 s window, but predates the wake-up turn")
    }

    func testHookTurnStartRetiresTheStampToo() {
        var state = finishedWithBackground(atOffset: 20)
        state = Reducer.reduce(state, event(.userPromptSubmit, source: .hook, offset: 30))
        XCTAssertNil(record(state)?.evidence.metadata.backgroundActivityAt)
    }

    /// A sub-agent that appends during the new turn re-stamps, so it is still
    /// covered when that turn finishes.
    func testSubagentStampDuringTheTurnSurvivesToItsFinish() throws {
        var state = finishedWithBackground(atOffset: 20)
        state = Reducer.reduce(state, event(.localTurnActive, source: .localStore, offset: 30))
        state = Reducer.reduce(state, event(.localBackgroundActive, source: .localStore, offset: 33))
        state = Reducer.reduce(state, event(.localTurnIdle, source: .localStore, offset: 36))
        let session = try XCTUnwrap(projected(state, at: 40))
        XCTAssertEqual(session.backgroundActivityAt, base.addingTimeInterval(33))
        XCTAssertTrue(
            SessionSort.isBackgroundActive(
                session, now: base.addingTimeInterval(40), policy: policy))
    }

    func testStampAfterTheFinishStillPresentsAsBackground() throws {
        var state = finishedWithBackground(atOffset: 20)
        state = Reducer.reduce(state, event(.localTurnActive, source: .localStore, offset: 30))
        state = Reducer.reduce(state, event(.localTurnIdle, source: .localStore, offset: 36))
        state = Reducer.reduce(state, event(.localBackgroundActive, source: .localStore, offset: 38))
        let session = try XCTUnwrap(projected(state, at: 40))
        XCTAssertTrue(
            SessionSort.isBackgroundActive(
                session, now: base.addingTimeInterval(40), policy: policy))
    }

    /// Ordering: a turn start observed BEFORE the stamp must not clear it,
    /// whether it arrives late or is replayed.
    func testOlderTurnStartNeverClearsANewerStamp() {
        var state = finishedWithBackground(atOffset: 50)
        state = Reducer.reduce(
            state,
            event(
                .localTurnActive, source: .localStore,
                offset: 30, receivedOffset: 55))
        XCTAssertEqual(
            record(state)?.evidence.metadata.backgroundActivityAt,
            base.addingTimeInterval(50))
    }

    func testReplayedTurnStartDoesNotClearAStampSetDuringTheTurn() {
        var state = finishedWithBackground(atOffset: 20)
        state = Reducer.reduce(state, event(.localTurnActive, source: .localStore, offset: 30))
        state = Reducer.reduce(state, event(.localBackgroundActive, source: .localStore, offset: 33))
        state = Reducer.reduce(state, event(.localTurnActive, source: .localStore, offset: 30))
        state = Reducer.reduce(state, event(.localTurnActive, source: .localStore, offset: 34))
        XCTAssertEqual(
            record(state)?.evidence.metadata.backgroundActivityAt,
            base.addingTimeInterval(33),
            "a turn that is already working is not a new turn start")
    }

    func testLateHookTurnStartDoesNotClear() {
        var state = finishedWithBackground(atOffset: 20)
        state = Reducer.reduce(state, event(.userPromptSubmit, source: .hook, offset: 30))
        state = Reducer.reduce(state, event(.localBackgroundActive, source: .localStore, offset: 33))
        state = Reducer.reduce(state, event(.localTurnIdle, source: .localStore, offset: 36))
        // A hook older than the newest observation is a late hook.
        state = Reducer.reduce(state, event(.userPromptSubmit, source: .hook, offset: 31))
        XCTAssertEqual(
            record(state)?.evidence.metadata.backgroundActivityAt,
            base.addingTimeInterval(33))
    }

    // MARK: Symbol and rank

    func testSymbolShowsBackgroundBeforeFinishedAndInactive() throws {
        let state = finishedWithBackground(atOffset: 20)
        let session = try XCTUnwrap(projected(state, at: 30))
        XCTAssertEqual(
            StatusSymbol.symbol(
                for: session,
                now: base.addingTimeInterval(30),
                policy: policy), "🔵")
    }

    func testFreshBackgroundBeatsTheInactiveAgeStatement() throws {
        // Finish long ago, but a background append seconds ago: the fresh
        // evidence wins over the age statement.
        let lateAppend = policy.finishedHideAfter + 100
        var state = apply([
            event(.localSessionObserved, source: .localStore, offset: 0),
            event(.localTurnIdle, source: .localStore, offset: 10),
            // The scanner reaffirms a finished turn while the session stays on
            // the roster; the re-stamp moves observedAt, not activitySince, so
            // the age clock keeps counting from the original finish.
            event(.localTurnIdle, source: .localStore, offset: lateAppend),
            event(.localBackgroundActive, source: .localStore, offset: lateAppend),
        ])
        let now = lateAppend + 10
        let session = try XCTUnwrap(projected(state, at: now))
        XCTAssertTrue(
            SessionSort.isInactive(
                session, now: base.addingTimeInterval(now), policy: policy))
        XCTAssertTrue(
            SessionSort.shouldPresent(
                session, now: base.addingTimeInterval(now), policy: policy),
            "fresh child activity must delay presentation retirement")
        XCTAssertEqual(
            StatusSymbol.symbol(
                for: session,
                now: base.addingTimeInterval(now),
                policy: policy), "🔵",
            "background is current evidence and outranks inactive")
        XCTAssertFalse(
            SessionSort.rank(
                session,
                now: base.addingTimeInterval(now),
                policy: policy) == 4,
            "the resting drop is suspended while sub-agents append")

        let afterWindow = lateAppend + policy.backgroundActiveWindow + 1
        state = Reducer.reduce(
            state,
            event(
                .localTurnIdle, source: .localStore, offset: afterWindow))
        let quiet = try XCTUnwrap(projected(state, at: afterWindow))
        XCTAssertFalse(
            SessionSort.shouldPresent(
                quiet, now: base.addingTimeInterval(afterWindow), policy: policy),
            "the finished session retires once child activity is no longer fresh")
    }

    // MARK: Unverified whole-session completion (P1)
    //
    // Claude Code exposes no background completion edge, so background work
    // observed behind an ended main turn leaves "completion unverified" after
    // the 90 s activity window, never a plain "fertig".

    private func unverified(_ state: MonitorState) -> Date? {
        record(state)?.evidence.metadata.backgroundCompletionUnverifiedAt
    }

    /// The scanner re-confirms a transcript-backed status every 60 s while
    /// the session stays on the roster (`localStoreConfidenceDecay` = 90 s);
    /// the re-stamp moves observedAt, not activitySince.
    private func reaffirmed(
        _ state: MonitorState, _ kind: EventKind = .localTurnIdle,
        at offset: TimeInterval
    ) -> MonitorState {
        Reducer.reduce(state, event(kind, source: .localStore, offset: offset))
    }

    private func isUnverified(_ state: MonitorState, at offset: TimeInterval) throws -> Bool {
        let session = try XCTUnwrap(projected(state, at: offset))
        return SessionSort.isBackgroundCompletionUnverified(
            session, now: base.addingTimeInterval(offset), policy: policy)
    }

    func testBackgroundBehindAFinishedTurnRecordsUnverifiedCompletion() {
        let state = finishedWithBackground(atOffset: 20)
        XCTAssertEqual(unverified(state), base.addingTimeInterval(20))
        XCTAssertEqual(
            record(state)?.evidence.providerStatus?.activity, .turnFinished,
            "the fact qualifies the main-turn claim, it never replaces it")
    }

    /// P0 row 1: quiet work beyond the window. The activity claim expires on
    /// schedule, the 90 s window is not extended, and the finish is qualified.
    func testQuietBackgroundBeyondTheWindowIsUnverifiedNotFinished() throws {
        var state = finishedWithBackground(atOffset: 20)
        let inside = 20 + policy.backgroundActiveWindow
        state = reaffirmed(state, at: inside - 5)
        XCTAssertFalse(
            try isUnverified(state, at: inside),
            "inside the window the existing Hintergrundarbeit claim stays")
        let session = try XCTUnwrap(projected(state, at: inside))
        XCTAssertTrue(
            SessionSort.isBackgroundActive(
                session, now: base.addingTimeInterval(inside), policy: policy))

        let past = inside + 1
        let quiet = try XCTUnwrap(projected(state, at: past))
        XCTAssertFalse(
            SessionSort.isBackgroundActive(
                quiet, now: base.addingTimeInterval(past), policy: policy),
            "the 90 s window must not be extended")
        XCTAssertTrue(try isUnverified(state, at: past))
        XCTAssertEqual(quiet.activity, .turnFinished, "main-turn completion stays true")
        XCTAssertEqual(
            StatusSymbol.symbol(
                for: quiet, now: base.addingTimeInterval(past),
                policy: policy), "🟢?")
    }

    /// A foreground sub-agent appends while the main turn waits for it. The
    /// turn's end already proves that work finished, so evidence observed at
    /// or before the finish never records the fact.
    func testSubagentEvidenceFromInsideTheTurnRecordsNothing() throws {
        let state = apply([
            event(.localSessionObserved, source: .localStore, offset: 0),
            event(.localTurnActive, source: .localStore, offset: 5),
            event(.localBackgroundActive, source: .localStore, offset: 8),
            event(.localTurnIdle, source: .localStore, offset: 10),
            event(.localBackgroundActive, source: .localStore, offset: 10),
        ])
        XCTAssertNil(unverified(state))
        XCTAssertFalse(try isUnverified(state, at: 200))
    }

    func testProviderWithExactBackgroundEdgesRecordsNothing() {
        let grok = SessionKey(provider: "grok", providerSessionID: "g1")
        func grokEvent(_ kind: EventKind, _ offset: TimeInterval) -> SessionEvent {
            SessionEvent(
                eventID: UUID().uuidString, schemaVersion: 1, source: .localStore,
                observedAt: base.addingTimeInterval(offset),
                receivedAt: base.addingTimeInterval(offset),
                observation: SessionObservation(key: grok, cwd: "/repo"), kind: kind)
        }
        let state = [
            grokEvent(.localSessionObserved, 0), grokEvent(.localTurnIdle, 10),
            grokEvent(.localBackgroundActive, 20),
        ]
        .reduce(MonitorState.empty) { Reducer.reduce($0, $1) }
        XCTAssertNotNil(state.sessions[grok.storageKey]?.evidence.metadata.backgroundActivityAt)
        XCTAssertNil(
            state.sessions[grok.storageKey]?
                .evidence.metadata.backgroundCompletionUnverifiedAt,
            "Grok reports exact completed edges; silence there is not uncertainty")
    }

    /// P0 row 12: a new foreground turn supersedes older background evidence.
    func testNewTurnRetiresAnOlderUnverifiedFact() throws {
        var state = finishedWithBackground(atOffset: 20)
        state = Reducer.reduce(state, event(.localTurnActive, source: .localStore, offset: 30))
        state = Reducer.reduce(state, event(.localTurnIdle, source: .localStore, offset: 36))
        XCTAssertNil(unverified(state))
        XCTAssertFalse(try isUnverified(state, at: 300))
    }

    func testHookTurnStartRetiresTheUnverifiedFactToo() {
        var state = finishedWithBackground(atOffset: 20)
        state = Reducer.reduce(state, event(.userPromptSubmit, source: .hook, offset: 30))
        XCTAssertNil(unverified(state))
    }

    /// P0 row 12: a turn start observed BEFORE newer background evidence
    /// (late or replayed) must not erase that newer fact.
    func testOlderTurnStartNeverErasesANewerUnverifiedFact() {
        var state = finishedWithBackground(atOffset: 50)
        state = Reducer.reduce(
            state,
            event(
                .localTurnActive, source: .localStore,
                offset: 30, receivedOffset: 55))
        XCTAssertEqual(unverified(state), base.addingTimeInterval(50))
    }

    /// Background evidence after the new turn's own finish re-establishes it.
    func testBackgroundAfterTheNextFinishReestablishesTheFact() throws {
        var state = finishedWithBackground(atOffset: 20)
        state = Reducer.reduce(state, event(.localTurnActive, source: .localStore, offset: 30))
        state = Reducer.reduce(state, event(.localTurnIdle, source: .localStore, offset: 36))
        state = Reducer.reduce(state, event(.localBackgroundActive, source: .localStore, offset: 38))
        XCTAssertEqual(unverified(state), base.addingTimeInterval(38))
        let past = 38 + policy.backgroundActiveWindow + 5
        state = reaffirmed(state, at: past - 5)
        XCTAssertTrue(try isUnverified(state, at: past))
    }

    func testOlderBackgroundEvidenceNeverRegressesTheFact() {
        var state = finishedWithBackground(atOffset: 40)
        state = Reducer.reduce(
            state,
            event(
                .localBackgroundActive, source: .localStore,
                offset: 25, receivedOffset: 45))
        XCTAssertEqual(unverified(state), base.addingTimeInterval(40))
    }

    /// P0 row 13: a stamp beyond the arrival clock is no evidence.
    func testFutureDatedBackgroundRecordsNoUnverifiedFact() {
        var state = apply([
            event(.localSessionObserved, source: .localStore, offset: 0),
            event(.localTurnIdle, source: .localStore, offset: 10),
        ])
        state = Reducer.reduce(
            state,
            event(
                .localBackgroundActive, source: .localStore,
                offset: 3_600, receivedOffset: 20))
        XCTAssertNil(unverified(state))
    }

    func testFutureFactInStateNeverProjectsAsUnverified() throws {
        var state = apply([
            event(.localSessionObserved, source: .localStore, offset: 0),
            event(.localTurnIdle, source: .localStore, offset: 10),
        ])
        state.sessions[key.storageKey]?.evidence.metadata.backgroundCompletionUnverifiedAt =
            base.addingTimeInterval(3_600)
        XCTAssertFalse(try isUnverified(state, at: 200))
    }

    func testBogusStoredFutureFactIsHealedByTheNextRealObservation() {
        var state = apply([
            event(.localSessionObserved, source: .localStore, offset: 0),
            event(.localTurnIdle, source: .localStore, offset: 10),
        ])
        state.sessions[key.storageKey]?.evidence.metadata.backgroundCompletionUnverifiedAt =
            base.addingTimeInterval(7_200)
        state = Reducer.reduce(state, event(.localBackgroundActive, source: .localStore, offset: 30))
        XCTAssertEqual(unverified(state), base.addingTimeInterval(30))
    }

    /// P0 row 6: root end clears the fact and nothing revives the root.
    func testSessionEndClearsTheFactAndTheRootStaysDead() throws {
        var state = finishedWithBackground(atOffset: 20)
        state = Reducer.reduce(state, event(.sessionEnd, source: .hook, offset: 30))
        XCTAssertNil(unverified(state))
        state = Reducer.reduce(state, event(.localBackgroundActive, source: .localStore, offset: 40))
        XCTAssertNil(unverified(state), "an ended root records nothing")
        if case .ended = try XCTUnwrap(record(state)).evidence.liveness.assessment {
        } else {
            XCTFail("background evidence must not revive an ended root")
        }
        XCTAssertFalse(try isUnverified(state, at: 200))
    }

    func testMissingRootProcessClearsTheFactAndRecordsNoNewOne() throws {
        var state = finishedWithBackground(atOffset: 20)
        state = Reducer.reduce(state, event(.processMissing, source: .system, offset: 30))
        XCTAssertNil(unverified(state))
        state = Reducer.reduce(state, event(.localBackgroundActive, source: .localStore, offset: 40))
        XCTAssertNil(unverified(state))
        let session = try XCTUnwrap(projected(state, at: 200))
        XCTAssertEqual(session.lifecycle, .stale, "a file mtime never revives a missing process")
        XCTAssertFalse(
            SessionSort.isBackgroundCompletionUnverified(
                session, now: base.addingTimeInterval(200), policy: policy))
    }

    /// A wake suspicion is not a root end: the fact survives it, but the
    /// stale root projects as uncertain, never as the qualified finish.
    func testWakeSuspicionKeepsTheFactButStaleWins() throws {
        var state = finishedWithBackground(atOffset: 20)
        state = Reducer.reduce(state, event(.wake, source: .system, offset: 30))
        XCTAssertEqual(unverified(state), base.addingTimeInterval(20))
        XCTAssertFalse(try isUnverified(state, at: 200), "stale exits first")
    }

    /// P0 rows 4 and 5: a blocker keeps its primary state, the fact only
    /// qualifies it.
    func testPermissionRequestKeepsItsPrimaryStateAndIsQualified() throws {
        var state = finishedWithBackground(atOffset: 20)
        state = Reducer.reduce(
            state,
            event(
                .localTurnAwaitingPermission,
                source: .localStore, offset: 25))
        state = reaffirmed(state, .localTurnAwaitingPermission, at: 190)
        let session = try XCTUnwrap(projected(state, at: 200))
        XCTAssertEqual(session.activity, .needsInput(.permission))
        XCTAssertTrue(
            SessionSort.isBackgroundCompletionUnverified(
                session, now: base.addingTimeInterval(200), policy: policy))
        XCTAssertEqual(
            SessionSort.rank(
                session, now: base.addingTimeInterval(200),
                policy: policy), 0, "blocker rank unchanged")
        XCTAssertEqual(
            StatusSymbol.symbol(
                for: session, now: base.addingTimeInterval(200),
                policy: policy), "🟡")
    }

    func testErrorKeepsItsPrimaryStateAndIsQualified() throws {
        var state = finishedWithBackground(atOffset: 20)
        state = Reducer.reduce(state, event(.stopFailure, source: .hook, offset: 25))
        let session = try XCTUnwrap(projected(state, at: 200))
        XCTAssertEqual(session.activity, .error)
        XCTAssertTrue(
            SessionSort.isBackgroundCompletionUnverified(
                session, now: base.addingTimeInterval(200), policy: policy))
        XCTAssertEqual(
            StatusSymbol.symbol(
                for: session, now: base.addingTimeInterval(200),
                policy: policy), "⚠️")
    }

    func testWorkingTurnIsNeverQualified() throws {
        var state = finishedWithBackground(atOffset: 20)
        state = Reducer.reduce(state, event(.localTurnActive, source: .localStore, offset: 30))
        state = Reducer.reduce(state, event(.localBackgroundActive, source: .localStore, offset: 32))
        state = reaffirmed(state, .localTurnActive, at: 190)
        let session = try XCTUnwrap(projected(state, at: 200))
        XCTAssertEqual(session.activity, .working)
        XCTAssertFalse(
            SessionSort.isBackgroundCompletionUnverified(
                session, now: base.addingTimeInterval(200), policy: policy))
    }

    func testLegacyProjectionCarriesTheUnverifiedFact() throws {
        let state = reaffirmed(finishedWithBackground(atOffset: 20), at: 190)
        let session = try XCTUnwrap(projectedLegacy(state, at: 200))
        XCTAssertEqual(session.backgroundCompletionUnverifiedAt, base.addingTimeInterval(20))
        XCTAssertTrue(
            SessionSort.isBackgroundCompletionUnverified(
                session, now: base.addingTimeInterval(200), policy: policy))
    }

    func testAgedFinishWithTheFactKeepsInactiveAndIsQualified() throws {
        let now = 10 + policy.finishedInactiveAfter + 5
        let state = reaffirmed(finishedWithBackground(atOffset: 20), at: now - 5)
        let session = try XCTUnwrap(projected(state, at: now))
        XCTAssertTrue(
            SessionSort.isInactive(
                session, now: base.addingTimeInterval(now),
                policy: policy))
        XCTAssertEqual(
            StatusSymbol.symbol(
                for: session, now: base.addingTimeInterval(now),
                policy: policy), "🟣?")
    }

    // MARK: Provider gate (P5, ADR-022 note of 2026-10-09)

    /// Only Claude Code lacks a background completion edge. Codex persists no
    /// background edge at all and Grok persists its own completion snapshot,
    /// so a background event behind a finished Codex turn, aged past the
    /// window, records no unverified completion and reads as a plain finish.
    func testOnlyClaudeCodeRecordsUnverifiedBackgroundCompletion() throws {
        XCTAssertEqual(Reducer.providersWithoutBackgroundCompletionEdge, ["claude-code"])
        XCTAssertFalse(Reducer.providersWithoutBackgroundCompletionEdge.contains("codex"))
        XCTAssertFalse(Reducer.providersWithoutBackgroundCompletionEdge.contains("grok"))

        let codex = SessionKey(provider: "codex", providerSessionID: "c1")
        func codexEvent(_ kind: EventKind, offset: TimeInterval) -> SessionEvent {
            SessionEvent(
                eventID: UUID().uuidString, schemaVersion: 1, source: .localStore,
                observedAt: base.addingTimeInterval(offset),
                receivedAt: base.addingTimeInterval(offset),
                observation: SessionObservation(key: codex, cwd: "/repo"), kind: kind)
        }
        let past = 20 + policy.backgroundActiveWindow + 30
        let state = [
            codexEvent(.localSessionObserved, offset: 0),
            codexEvent(.localTurnIdle, offset: 10),
            codexEvent(.localBackgroundActive, offset: 20),
            codexEvent(.localTurnIdle, offset: past - 5),
        ].reduce(MonitorState.empty) { Reducer.reduce($0, $1) }

        let stored = try XCTUnwrap(state.sessions[codex.storageKey])
        XCTAssertEqual(stored.evidence.metadata.backgroundActivityAt, base.addingTimeInterval(20))
        XCTAssertNil(stored.evidence.metadata.backgroundCompletionUnverifiedAt)
        let now = base.addingTimeInterval(past)
        let session = SessionProjector.project(stored, now: now)
        XCTAssertFalse(SessionSort.isBackgroundActive(session, now: now, policy: policy))
        XCTAssertFalse(SessionSort.isBackgroundCompletionUnverified(session, now: now, policy: policy))
        XCTAssertEqual(session.activity, .turnFinished)
        XCTAssertEqual(StatusSymbol.symbol(for: session, now: now, policy: policy), "🟢")
    }
}
