import XCTest
@testable import DomainCore

/// The full conflict table between hook evidence and local file evidence.
///
/// Every row states what a user would see, not just what a field contains.
final class LocalStoreFusionTests: XCTestCase {

    let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
    let base = Date(timeIntervalSince1970: 4_000_000)
    let policy = ProjectionPolicy()

    private func event(
        _ kind: EventKind, source: EventSource, offset: TimeInterval,
        id: String = UUID().uuidString
    ) -> SessionEvent {
        SessionEvent(
            eventID: id, schemaVersion: 1, source: source,
            observedAt: base.addingTimeInterval(offset),
            receivedAt: base.addingTimeInterval(offset),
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

    private func knownMissingProcess() -> MonitorState {
        let start = SessionEvent(
            eventID: "known-process", schemaVersion: 1,
            source: .hook, observedAt: base, receivedAt: base,
            observation: SessionObservation(
                key: key, parentPID: 4242,
                processTree: [4242], processStartTimeMicros: 100), kind: .sessionStart)
        let missing = SessionEvent(
            eventID: "missing-process", schemaVersion: 1,
            source: .system, sensorID: SensorID(kind: .process, instance: "lifecycle"),
            providerVersion: nil, observedAt: base.addingTimeInterval(90), receivedAt: base.addingTimeInterval(90),
            observation: SessionObservation(key: key), kind: .processMissing)
        return apply([start, missing])
    }

    func testLocalStatusAndMetadataCannotClearKnownMissingProcessOrItsLedger() throws {
        for kind in [
            EventKind.localTurnIdle, .localTurnLimitReached, .localTurnInterrupted,
            .localTurnAwaitingPermission, .localTurnActive,
            .localSessionObserved, .metadataOnly,
        ] {
            let initial = knownMissingProcess()
            let state = Reducer.reduce(initial, event(kind, source: .localStore, offset: 120))
            let before = try XCTUnwrap(record(initial))
            let after = try XCTUnwrap(record(state))
            XCTAssertEqual(after.evidence.liveness, before.evidence.liveness, "\(kind)")
            XCTAssertEqual(after.evidence.livenessLedger, before.evidence.livenessLedger, "\(kind)")
            XCTAssertEqual(projected(state, at: 120)?.lifecycle, .stale, "\(kind)")
            XCTAssertEqual(projectedLegacy(state, at: 120)?.lifecycle, .stale, "\(kind)")
        }
    }

    func testFreshMatchingProcessConfirmationClearsMissingAssessment() {
        let confirmation = SessionEvent(
            eventID: "confirmed-process", schemaVersion: 1,
            source: .system, sensorID: SensorID(kind: .process, instance: "lifecycle"),
            providerVersion: nil, observedAt: base.addingTimeInterval(120), receivedAt: base.addingTimeInterval(120),
            observation: SessionObservation(key: key), kind: .livenessConfirmed)
        let state = Reducer.reduce(knownMissingProcess(), confirmation)
        XCTAssertEqual(record(state)?.evidence.liveness.assessment, .live)
        XCTAssertEqual(projected(state, at: 120)?.lifecycle, .live)
    }

    /// PA-01: the roster drops an exited entry minutes after the failed probe,
    /// and its grace-delayed miss must not restart the hide and end clocks.
    func testALaterMissKeepsTheEstablishedProcessMissingSince() throws {
        let state = Reducer.reduce(
            knownMissingProcess(), event(.processMissing, source: .localStore, offset: 360))
        let liveness = try XCTUnwrap(record(state)).evidence.liveness
        XCTAssertEqual(
            liveness.assessment, .staleSuspected(reason: .processMissing, since: base.addingTimeInterval(90)))
        XCTAssertEqual(liveness.observedAt, base.addingTimeInterval(360))
        for session in [try XCTUnwrap(projected(state, at: 380)), try XCTUnwrap(projectedLegacy(state, at: 380))] {
            XCTAssertFalse(SessionSort.shouldPresent(session, now: base.addingTimeInterval(380), policy: policy))
        }
    }

    func testAMissAfterARevivalStartsAFreshSince() throws {
        let revived = Reducer.reduce(
            knownMissingProcess(), event(.livenessConfirmed, source: .system, offset: 120))
        let state = Reducer.reduce(revived, event(.processMissing, source: .system, offset: 300))
        XCTAssertEqual(
            try XCTUnwrap(record(state)).evidence.liveness.assessment,
            .staleSuspected(reason: .processMissing, since: base.addingTimeInterval(300)))
    }

    func testFirstProbeMissCapsExactConfidenceUntilTheProcessIsConfirmed() {
        let state = apply([
            event(.sessionStart, source: .hook, offset: 0),
            event(.userPromptSubmit, source: .hook, offset: 1),
            event(.processUnconfirmed, source: .system, offset: 2),
        ])
        XCTAssertEqual(projected(state, at: 2)?.lifecycle, .live)
        XCTAssertEqual(projected(state, at: 2)?.confidence, .heuristic)
        XCTAssertEqual(projectedLegacy(state, at: 2)?.confidence, .heuristic)
        XCTAssertEqual(projected(state, at: 2)?.activity, .working)

        let beat = Reducer.reduce(state, event(.localHeartbeat, source: .localStore, offset: 3))
        XCTAssertNotNil(record(beat)?.evidence.liveness.processUnconfirmedSince)
        XCTAssertEqual(projected(beat, at: 3)?.confidence, .heuristic)

        // A10: the confirmation clears the doubt about the PROCESS, but it is
        // not evidence about the session state. The hook claim from offset 1
        // stays heuristic until a newer hook speaks (rule 1).
        let back = Reducer.reduce(beat, event(.livenessConfirmed, source: .system, offset: 4))
        XCTAssertNil(record(back)?.evidence.liveness.processUnconfirmedSince)
        XCTAssertEqual(projected(back, at: 4)?.lifecycle, .live)
        XCTAssertEqual(projected(back, at: 4)?.activity, .working)
        XCTAssertEqual(projected(back, at: 4)?.confidence, .heuristic)
        XCTAssertEqual(projectedLegacy(back, at: 4)?.confidence, .heuristic)

        let fresh = Reducer.reduce(back, event(.userPromptSubmit, source: .hook, offset: 5))
        XCTAssertEqual(projected(fresh, at: 5)?.confidence, .exact)
        XCTAssertEqual(projectedLegacy(fresh, at: 5)?.confidence, .exact)
    }

    /// A10 guard against over-capping: a hook that arrived AFTER the failed
    /// probe is fresh evidence and must keep its grade when the process is
    /// confirmed later. Only claims older than the doubt are capped.
    func testProbeRevivalDoesNotCapAHookNewerThanTheFailedProbe() {
        let state = apply([
            event(.sessionStart, source: .hook, offset: 0),
            event(.userPromptSubmit, source: .hook, offset: 1),
            event(.processUnconfirmed, source: .system, offset: 2),
            event(.userPromptSubmit, source: .hook, offset: 3),
        ])
        XCTAssertNotNil(
            record(state)?.evidence.liveness.processUnconfirmedSince,
            "a status hook does not clear the probe marker by itself")
        XCTAssertEqual(projected(state, at: 3)?.confidence, .heuristic)

        let confirmed = Reducer.reduce(state, event(.livenessConfirmed, source: .system, offset: 4))
        XCTAssertNil(record(confirmed)?.evidence.liveness.processUnconfirmedSince)
        XCTAssertEqual(projected(confirmed, at: 4)?.confidence, .exact)
        XCTAssertEqual(projectedLegacy(confirmed, at: 4)?.confidence, .exact)
    }

    /// A10: the same cap applies to a wake suspicion revived by the probe,
    /// and a routine confirmation of a never-doubted session changes nothing.
    func testProbeRevivalAfterWakeStaysHeuristicButRoutineConfirmationKeepsExact() {
        let healthy = apply([
            event(.sessionStart, source: .hook, offset: 0),
            event(.userPromptSubmit, source: .hook, offset: 1),
            event(.livenessConfirmed, source: .system, offset: 2),
        ])
        XCTAssertEqual(projected(healthy, at: 2)?.confidence, .exact)
        XCTAssertEqual(projectedLegacy(healthy, at: 2)?.confidence, .exact)

        let woke = Reducer.reduce(healthy, event(.wake, source: .system, offset: 10))
        XCTAssertEqual(projected(woke, at: 10)?.lifecycle, .stale)
        let revived = Reducer.reduce(woke, event(.livenessConfirmed, source: .system, offset: 11))
        XCTAssertEqual(record(revived)?.evidence.liveness.assessment, .live)
        XCTAssertEqual(projected(revived, at: 11)?.lifecycle, .live)
        XCTAssertEqual(projected(revived, at: 11)?.confidence, .heuristic)
        XCTAssertEqual(projectedLegacy(revived, at: 11)?.confidence, .heuristic)
        XCTAssertEqual(record(revived)?.evidence.providerStatus?.confidence, .heuristic)
        XCTAssertEqual(
            record(revived)?.evidence.providerStatus?.source, .hook,
            "the claim keeps its origin; only its grade is capped")
        let ledger = record(revived)?.evidence.statusLedger ?? [:]
        XCTAssertFalse(ledger.isEmpty)
        XCTAssertTrue(
            ledger.values.allSatisfy { $0.confidence == .heuristic },
            "the fusion ledger is capped directly, not only via the slot: \(ledger)")
    }

    /// A10 review F1: the doubt point must outlive the revival. A status hook
    /// observed BEFORE the doubt but delivered after the probe revived the
    /// session (relay buffer across a sleep) describes the pre-doubt state
    /// and must not restore exact in either projection. A hook observed
    /// after the doubt still does.
    func testLatePreDoubtHookAfterProbeRevivalStaysHeuristic() {
        let capped = apply([
            event(.sessionStart, source: .hook, offset: 0),
            event(.userPromptSubmit, source: .hook, offset: 3),
            event(.wake, source: .system, offset: 8),
            event(.livenessConfirmed, source: .system, offset: 9),
        ])
        XCTAssertEqual(projected(capped, at: 9)?.confidence, .heuristic, "precondition: capped")

        let buffered = Reducer.reduce(capped, event(.stop(windowFocused: false), source: .hook, offset: 6))
        XCTAssertEqual(projected(buffered, at: 10)?.lifecycle, .live)
        XCTAssertEqual(projected(buffered, at: 10)?.confidence, .heuristic)
        XCTAssertEqual(projectedLegacy(buffered, at: 10)?.confidence, .heuristic)
        XCTAssertNotEqual(record(buffered)?.evidence.providerStatus?.confidence, .exact)
        XCTAssertTrue(
            record(buffered)?.evidence.statusLedger.values
                .allSatisfy { $0.confidence == .heuristic } ?? false)

        let fresh = Reducer.reduce(buffered, event(.userPromptSubmit, source: .hook, offset: 8.5))
        XCTAssertEqual(
            projected(fresh, at: 10)?.confidence, .exact,
            "a hook newer than the doubt is fresh evidence")
        XCTAssertEqual(projectedLegacy(fresh, at: 10)?.confidence, .exact)
        XCTAssertEqual(projected(fresh, at: 10)?.activity, .working)
    }

    /// Over-cap guard for F1: a routine confirmation of a never-doubted
    /// session must not turn later out-of-order hooks into late ones.
    func testRoutineConfirmationDoesNotMakeAnOutOfOrderHookLate() {
        let state = apply([
            event(.sessionStart, source: .hook, offset: 0),
            event(.userPromptSubmit, source: .hook, offset: 3),
            event(.livenessConfirmed, source: .system, offset: 9),
            event(.stop(windowFocused: false), source: .hook, offset: 6),
        ])
        XCTAssertEqual(record(state)?.evidence.metadata.lastObservedAt, base.addingTimeInterval(6))
        XCTAssertEqual(projected(state, at: 10)?.activity, .turnFinished)
        XCTAssertEqual(projected(state, at: 10)?.confidence, .exact)
        XCTAssertEqual(projectedLegacy(state, at: 10)?.confidence, .exact)
    }

    /// A10 review round 2, F1: the probe is not the only reviver. A hook kind
    /// that carries no status (`toolCompleted` without a pending permission,
    /// `metadataOnly`, `sessionStart` on an already-known session) proves the
    /// process spoke, not what state the session is in. Reviving a wake
    /// doubt through it must cap the pre-doubt exact claim exactly like the
    /// probe does; a later status hook restores exact.
    func testStatusLessHookRevivalAfterWakeStaysHeuristic() {
        for kind in [EventKind.toolCompleted, .metadataOnly, .sessionStart] {
            let woke = apply([
                event(.sessionStart, source: .hook, offset: 0),
                event(.userPromptSubmit, source: .hook, offset: 1),
                event(.wake, source: .system, offset: 8),
            ])
            XCTAssertEqual(projected(woke, at: 8)?.lifecycle, .stale, "\(kind)")

            let revived = Reducer.reduce(woke, event(kind, source: .hook, offset: 9))
            XCTAssertEqual(record(revived)?.evidence.liveness.assessment, .live, "\(kind)")
            XCTAssertEqual(projected(revived, at: 10)?.lifecycle, .live, "\(kind)")
            XCTAssertEqual(projected(revived, at: 10)?.activity, .working, "\(kind)")
            XCTAssertEqual(projected(revived, at: 10)?.confidence, .heuristic, "\(kind)")
            XCTAssertEqual(projectedLegacy(revived, at: 10)?.confidence, .heuristic, "\(kind)")
            let ledger = record(revived)?.evidence.statusLedger ?? [:]
            XCTAssertFalse(ledger.isEmpty, "\(kind)")
            XCTAssertTrue(ledger.values.allSatisfy { $0.confidence == .heuristic }, "\(kind): \(ledger)")

            let fresh = Reducer.reduce(revived, event(.userPromptSubmit, source: .hook, offset: 10))
            XCTAssertEqual(projected(fresh, at: 11)?.confidence, .exact, "\(kind)")
            XCTAssertEqual(projectedLegacy(fresh, at: 11)?.confidence, .exact, "\(kind)")
        }
    }

    /// A10 review round 2, F1: a readable local artifact revives a wake doubt
    /// too (`localSessionObserved`). It is heuristic evidence by contract
    /// (G7) and cannot vouch for a pre-doubt exact hook claim. The doubt
    /// point must also become durable on this path, so a buffered pre-doubt
    /// status hook delivered afterwards stays late.
    func testLocalStoreRevivalAfterWakeStaysHeuristicAndPinsTheDoubt() {
        let woke = apply([
            event(.sessionStart, source: .hook, offset: 0),
            event(.userPromptSubmit, source: .hook, offset: 3),
            event(.wake, source: .system, offset: 8),
        ])
        let revived = Reducer.reduce(woke, event(.localSessionObserved, source: .localStore, offset: 9))
        XCTAssertEqual(record(revived)?.evidence.liveness.assessment, .live)
        XCTAssertEqual(projected(revived, at: 10)?.lifecycle, .live)
        XCTAssertEqual(projected(revived, at: 10)?.activity, .working)
        XCTAssertEqual(projected(revived, at: 10)?.confidence, .heuristic)
        XCTAssertEqual(projectedLegacy(revived, at: 10)?.confidence, .heuristic)
        let ledger = record(revived)?.evidence.statusLedger ?? [:]
        XCTAssertFalse(ledger.isEmpty)
        XCTAssertTrue(ledger.values.allSatisfy { $0.confidence == .heuristic }, "\(ledger)")

        let buffered = Reducer.reduce(revived, event(.stop(windowFocused: false), source: .hook, offset: 6))
        XCTAssertEqual(
            projected(buffered, at: 10)?.confidence, .heuristic,
            "a pre-doubt hook delivered after a local-store revival is late")
        XCTAssertEqual(projectedLegacy(buffered, at: 10)?.confidence, .heuristic)
        XCTAssertNotEqual(projected(buffered, at: 10)?.activity, .turnFinished)

        let fresh = Reducer.reduce(buffered, event(.userPromptSubmit, source: .hook, offset: 10))
        XCTAssertEqual(projected(fresh, at: 11)?.confidence, .exact)
        XCTAssertEqual(projectedLegacy(fresh, at: 11)?.confidence, .exact)
    }

    /// Stop-rule guard for the shared cap: the status written by the very
    /// hook that clears the doubt is newer than the doubt point and keeps
    /// its exact grade, in the slot and in the ledger.
    func testStatusHookNewerThanTheDoubtRestoresExactWhenItRevives() {
        let revived = apply([
            event(.sessionStart, source: .hook, offset: 0),
            event(.userPromptSubmit, source: .hook, offset: 3),
            event(.wake, source: .system, offset: 8),
            event(.stop(windowFocused: false), source: .hook, offset: 9),
        ])
        XCTAssertEqual(record(revived)?.evidence.liveness.assessment, .live)
        XCTAssertEqual(projected(revived, at: 10)?.lifecycle, .live)
        XCTAssertEqual(projected(revived, at: 10)?.activity, .turnFinished)
        XCTAssertEqual(projected(revived, at: 10)?.confidence, .exact)
        XCTAssertEqual(projectedLegacy(revived, at: 10)?.confidence, .exact)
        XCTAssertEqual(record(revived)?.evidence.providerStatus?.confidence, .exact)
        let ledger = record(revived)?.evidence.statusLedger ?? [:]
        XCTAssertTrue(
            ledger.values.contains { $0.confidence == .exact && $0.observedAt == base.addingTimeInterval(9) },
            "\(ledger)")
    }

    /// A10 review round 2, F2: one tie convention. A claim observed exactly
    /// at the doubt point is pre-doubt: it is capped when it arrives before
    /// the revival and treated as late when it arrives after it. A claim
    /// one tick newer restores exact on both sides.
    func testHookExactlyAtTheDoubtPointIsPreDoubtBeforeAndAfterTheRevival() {
        let woke = apply([
            event(.sessionStart, source: .hook, offset: 0),
            event(.userPromptSubmit, source: .hook, offset: 3),
            event(.wake, source: .system, offset: 8),
        ])

        let before = Reducer.reduce(woke, event(.stop(windowFocused: false), source: .hook, offset: 8))
        XCTAssertEqual(record(before)?.evidence.liveness.assessment, .live, "the tie hook still revives")
        XCTAssertEqual(projected(before, at: 9)?.confidence, .heuristic, "delivered before the revival")
        XCTAssertEqual(projectedLegacy(before, at: 9)?.confidence, .heuristic)
        XCTAssertTrue(
            record(before)?.evidence.statusLedger.values
                .allSatisfy { $0.confidence == .heuristic } ?? false)

        let capped = Reducer.reduce(woke, event(.livenessConfirmed, source: .system, offset: 9))
        let after = Reducer.reduce(capped, event(.stop(windowFocused: false), source: .hook, offset: 8))
        XCTAssertEqual(projected(after, at: 9.5)?.confidence, .heuristic, "delivered after the revival")
        XCTAssertEqual(projectedLegacy(after, at: 9.5)?.confidence, .heuristic)
        XCTAssertNotEqual(projected(after, at: 9.5)?.activity, .turnFinished)
        XCTAssertTrue(
            record(after)?.evidence.statusLedger.values
                .allSatisfy { $0.confidence == .heuristic } ?? false)

        let freshBefore = Reducer.reduce(woke, event(.stop(windowFocused: false), source: .hook, offset: 8.001))
        XCTAssertEqual(projected(freshBefore, at: 9)?.confidence, .exact)
        XCTAssertEqual(projectedLegacy(freshBefore, at: 9)?.confidence, .exact)
        let freshAfter = Reducer.reduce(capped, event(.stop(windowFocused: false), source: .hook, offset: 8.001))
        XCTAssertEqual(projected(freshAfter, at: 9.5)?.confidence, .exact)
        XCTAssertEqual(projectedLegacy(freshAfter, at: 9.5)?.confidence, .exact)
        XCTAssertEqual(projected(freshAfter, at: 9.5)?.activity, .turnFinished)
    }

    /// Review round 2, "not verifiable": a local heartbeat between the doubt
    /// and the revival re-stamps the slot of a hook that is NEWER than the
    /// doubt. The ledger keeps the hook's own timestamp, so the cap must
    /// leave that claim exact (no over-cap) in both projections.
    func testHeartbeatBetweenDoubtAndRevivalDoesNotDowngradeAHookNewerThanTheDoubt() {
        let state = apply([
            event(.sessionStart, source: .hook, offset: 0),
            event(.userPromptSubmit, source: .hook, offset: 1),
            event(.processUnconfirmed, source: .system, offset: 2),
            event(.stop(windowFocused: false), source: .hook, offset: 3),
            event(.localHeartbeat, source: .localStore, offset: 4),
            event(.livenessConfirmed, source: .system, offset: 5),
        ])
        XCTAssertNil(record(state)?.evidence.liveness.processUnconfirmedSince)
        XCTAssertEqual(projected(state, at: 5)?.activity, .turnFinished)
        XCTAssertEqual(projected(state, at: 5)?.confidence, .exact)
        XCTAssertEqual(projectedLegacy(state, at: 5)?.confidence, .exact)
        XCTAssertEqual(record(state)?.evidence.providerStatus?.confidence, .exact)
    }

    /// Review finding 2026-10-01: the failed-probe marker is ordered like any
    /// other liveness evidence. A delayed older confirmation cannot clear a
    /// newer failure, and a delayed older failure cannot mark a session whose
    /// newer confirmation already arrived.
    func testFailedProbeMarkerIsOrderedAgainstConfirmations() {
        let failedThenOldConfirm = apply([
            event(.sessionStart, source: .hook, offset: 0),
            event(.livenessConfirmed, source: .system, offset: 1),
            event(.processUnconfirmed, source: .system, offset: 10),
            event(.livenessConfirmed, source: .system, offset: 9),
        ])
        XCTAssertNotNil(record(failedThenOldConfirm)?.evidence.liveness.processUnconfirmedSince)
        XCTAssertEqual(projected(failedThenOldConfirm, at: 10)?.confidence, .heuristic)

        let confirmedThenOldFailure = apply([
            event(.sessionStart, source: .hook, offset: 0),
            event(.livenessConfirmed, source: .system, offset: 12),
            event(.processUnconfirmed, source: .system, offset: 10),
        ])
        XCTAssertNil(record(confirmedThenOldFailure)?.evidence.liveness.processUnconfirmedSince)

        let newerConfirm = Reducer.reduce(
            failedThenOldConfirm,
            event(.livenessConfirmed, source: .system, offset: 11))
        XCTAssertNil(record(newerConfirm)?.evidence.liveness.processUnconfirmedSince)
    }

    func testFreshHookCanConfirmActivityAfterKnownProcessLossButOlderHookCannot() {
        let initial = knownMissingProcess()
        let old = Reducer.reduce(initial, event(.userPromptSubmit, source: .hook, offset: 30))
        XCTAssertEqual(record(old)?.evidence.liveness, record(initial)?.evidence.liveness)
        let fresh = Reducer.reduce(initial, event(.userPromptSubmit, source: .hook, offset: 120))
        XCTAssertEqual(record(fresh)?.evidence.liveness.assessment, .live)
        XCTAssertEqual(projected(fresh, at: 120)?.lifecycle, .live)
    }

    func testExactNewProcessGenerationCanReplaceMissingGeneration() {
        let restart = SessionEvent(
            eventID: "replacement-process", schemaVersion: 1,
            source: .hook, observedAt: base.addingTimeInterval(120),
            receivedAt: base.addingTimeInterval(120),
            observation: SessionObservation(
                key: key, parentPID: 4242,
                processTree: [4242], processStartTimeMicros: 200), kind: .sessionStart)
        let state = Reducer.reduce(knownMissingProcess(), restart)
        XCTAssertEqual(record(state)?.identity.process, ProcessIdentity(pid: 4242, startTimeMicros: 200))
        XCTAssertEqual(record(state)?.evidence.liveness.assessment, .live)
        XCTAssertEqual(projected(state, at: 120)?.lifecycle, .live)
    }

    // MARK: The load-bearing regression guard

    /// If `.localStore` ever advanced `metadata.lastObservedAt`, the continuous
    /// heartbeat would park that clock at ~now and `isLateHook` would then
    /// discard EVERY hook event: the exact source would go dark silently, and
    /// only this test would notice.
    func testLocalStoreDoesNotAdvanceLastObservedAtSoHooksStayLive() {
        var state = apply([
            event(.userPromptSubmit, source: .hook, offset: 0),
            event(.localHeartbeat, source: .localStore, offset: 300),
            event(.localTurnActive, source: .localStore, offset: 300),
            event(.localSessionObserved, source: .localStore, offset: 300),
        ])
        // The hook clock must be exactly where the last HOOK left it.
        XCTAssertEqual(record(state)?.evidence.metadata.lastObservedAt, base)

        // A later hook is therefore not late and is applied normally.
        state = Reducer.reduce(state, event(.stop(windowFocused: false), source: .hook, offset: 301))
        XCTAssertEqual(
            projected(state, at: 302)?.activity, .turnFinished,
            "a hook arriving after local activity must still be applied")
        XCTAssertEqual(projected(state, at: 302)?.confidence, .exact)
    }

    /// The same guard from the other side: a hook that is genuinely older than
    /// the hook clock still may not rewrite status, exactly as before.
    func testHookLateGuardIsUnchangedByLocalEvidence() {
        var state = apply([
            event(.userPromptSubmit, source: .hook, offset: 100),
            event(.localHeartbeat, source: .localStore, offset: 300),
        ])
        state = Reducer.reduce(state, event(.sessionStart, source: .hook, offset: 50))
        XCTAssertEqual(projected(state, at: 400)?.activity, .working)
    }

    // MARK: Conflict table

    /// Row 1: an older transcript line cannot undo a newer hook.
    func testOlderLocalObservationNeverOverridesNewerHook() {
        let state = apply([
            event(.stop(windowFocused: false), source: .hook, offset: 0),
            event(.localTurnActive, source: .localStore, offset: -30),
        ])
        XCTAssertEqual(projected(state, at: 1)?.activity, .turnFinished)
    }

    /// Row 2: inside the hook freshness window the hook is the better witness
    /// of the same moment, and the attempt leaves a breadcrumb.
    func testLocalObservationInsideHookFreshnessIsSuppressedWithBreadcrumb() {
        let state = apply([
            event(.stop(windowFocused: false), source: .hook, offset: 0),
            event(.localTurnActive, source: .localStore, offset: 5),
        ])
        XCTAssertEqual(projected(state, at: 6)?.activity, .turnFinished)
        XCTAssertTrue(
            record(state)?.history.entries.contains {
                $0.kind == HistoryKinds.suppressedProviderOverride
            } ?? false)
    }

    /// Row 3: only after the exact hook TTL expires may a genuinely new local
    /// turn become the best available recovery evidence.
    func testLocalObservationBeyondExactHookTTLOverridesTerminalEvidence() {
        let state = apply([
            event(.stop(windowFocused: false), source: .hook, offset: 0),
            event(.localTurnActive, source: .localStore, offset: 601),
        ])
        let session = projected(state, at: 602)
        XCTAssertEqual(session?.activity, .working)
        XCTAssertEqual(session?.confidence, .heuristic)
    }

    /// Row 4: a file-derived "finished" must never raise an unseen badge.
    func testLocalTurnIdleNeverMarksASessionUnseen() {
        let state = apply([
            event(.userPromptSubmit, source: .hook, offset: 0),
            event(.localTurnIdle, source: .localStore, offset: 601),
        ])
        XCTAssertEqual(projected(state, at: 602)?.activity, .turnFinished)
        XCTAssertEqual(projected(state, at: 602)?.attention, .seen)
    }

    /// Row 5 for the LEGACY slot (v1 semantics, the rollback path): a
    /// hook-sourced `working` keeps its source and its exact confidence while
    /// the transcript vouches for its freshness. This projection is what the
    /// user currently sees, so it must not drift.
    func testHeartbeatKeepsLegacyProjectionExactForRollback() {
        var state = heartbeatExtendedTurn()
        let session = projectedLegacy(state, at: 721)
        XCTAssertEqual(session?.activity, .working)
        XCTAssertEqual(session?.confidence, .exact)
        XCTAssertEqual(session?.activityChangedAt, base, "the visible duration stays truthful")
        XCTAssertEqual(record(state)?.evidence.providerStatus?.source, .hook)
        state = Reducer.reduce(state, event(.markSeen, source: .ui, offset: 721))
        XCTAssertEqual(projectedLegacy(state, at: 722)?.confidence, .exact)
    }

    /// Row 5 for V3: the long turn still does NOT decay into "uncertain" (the
    /// original complaint), but a heuristic file heartbeat may not launder the
    /// hook's exactness either. The fresh heartbeat slot carries the status at
    /// heuristic confidence; the hook slot ages out on its own TTL.
    func testHeartbeatDoesNotLaunderHookExactnessInFusionProjection() {
        let state = heartbeatExtendedTurn()
        let session = projected(state, at: 721)
        XCTAssertEqual(session?.activity, .working)
        XCTAssertEqual(session?.confidence, .heuristic)
        XCTAssertEqual(session?.fusionDecision.reason, .consensus)
        XCTAssertEqual(session?.activityChangedAt, base, "the visible duration stays truthful")
        XCTAssertEqual(
            record(state)?.evidence.statusLedger[SensorID(kind: .nativeHook).storageKey]?
                .observedAt,
            base,
            "the heartbeat must never re-stamp the hook's own ledger entry")
    }

    /// And once the heartbeats stop, V3 does reach "uncertain": freshness is
    /// borrowed, never granted permanently.
    func testHeartbeatExpiryLetsFusionDropToUnknown() {
        let state = heartbeatExtendedTurn()
        // 1300 s: beyond 2x the hook TTL (600 s) and far beyond the local
        // artifact TTL (90 s) measured from the last heartbeat at 720 s.
        let session = projected(state, at: 1300)
        XCTAssertEqual(session?.confidence, .unknown)
        XCTAssertEqual(session?.fusionDecision.reason, .expired)
        XCTAssertEqual(
            session?.activity, .unknown,
            "expired evidence must not keep a concrete activity")
        XCTAssertEqual(session?.lifecycle, .stale)
    }

    /// The heartbeat writes its OWN slot only. Writing to the source's default
    /// sensor ID would invent an `openTelemetry:default` entry that no sensor
    /// ever emitted, because the real OTLP sensor lives under "otlp-http".
    func testHeartbeatNeverFabricatesForeignSensorSlots() {
        let otlpSensor = SensorID(kind: .openTelemetry, instance: "otlp-http")
        var state = Reducer.reduce(
            MonitorState.empty,
            SessionEvent(
                eventID: "otlp-1", schemaVersion: 2, source: .openTelemetry,
                sensorID: otlpSensor, providerVersion: nil,
                observedAt: base, receivedAt: base,
                observation: SessionObservation(key: key, cwd: "/repo"),
                kind: .userPromptSubmit))
        state = Reducer.reduce(state, event(.localHeartbeat, source: .localStore, offset: 30))

        let ledger = record(state)?.evidence.statusLedger
        XCTAssertNil(
            ledger?[SensorID(kind: .openTelemetry).storageKey],
            "no sensor named openTelemetry:default ever emitted an event")
        XCTAssertEqual(
            ledger?[otlpSensor.storageKey]?.observedAt, base,
            "the real OTLP slot keeps its own freshness")
        let heartbeat = ledger?[SensorID(kind: .localArtifact).storageKey]
        XCTAssertEqual(heartbeat?.confidence, .heuristic)
        XCTAssertEqual(heartbeat?.observedAt, base.addingTimeInterval(30))
        XCTAssertTrue(heartbeat?.capabilities.contains(.heartbeat) ?? false)
    }

    private func heartbeatExtendedTurn() -> MonitorState {
        var state = apply([event(.userPromptSubmit, source: .hook, offset: 0)])
        XCTAssertEqual(
            projected(state, at: 700)?.confidence, .heuristic,
            "precondition: without a heartbeat it would already decay")
        for minute in stride(from: 60.0, through: 720.0, by: 60) {
            state = Reducer.reduce(
                state,
                event(
                    .localHeartbeat, source: .localStore,
                    offset: minute))
        }
        return state
    }

    /// Row 6: a session no hook ever announced becomes visible.
    func testLocalSourceCanCreateASessionFromNothing() {
        let state = apply([
            event(.localSessionObserved, source: .localStore, offset: 0),
            event(.localTurnActive, source: .localStore, offset: 1),
        ])
        let session = projected(state, at: 2)
        XCTAssertEqual(session?.activity, .working)
        XCTAssertEqual(session?.confidence, .heuristic)
        XCTAssertEqual(session?.lifecycle, .live)
    }

    /// Row 9: tool calls after a failure prove the agent is running again.
    func testWorkResumingAfterAnErrorIsAccepted() {
        let state = apply([
            event(.stopFailure, source: .hook, offset: 0),
            event(.localTurnActive, source: .localStore, offset: 601),
        ])
        XCTAssertEqual(projected(state, at: 602)?.activity, .working)
    }

    /// Row 10: a granted permission clears the stuck red badge.
    func testWorkResumingAfterAPermissionPromptIsAccepted() {
        let state = apply([
            event(.notification(.permissionPrompt), source: .hook, offset: 0),
            event(.localTurnActive, source: .localStore, offset: 601),
        ])
        XCTAssertEqual(projected(state, at: 602)?.activity, .working)
        XCTAssertEqual(
            projected(state, at: 602)?.attention, .unseen,
            "attention is the user's to clear, not the file's")
    }

    /// The load-bearing property of the local permission wait: the same sensor
    /// that raised it can lower it again immediately.
    ///
    /// `supersedes` refuses to let anything but exact evidence retract a
    /// blocking state, but it only ever compares DIFFERENT sensors; two
    /// observations from the same local source go through the ledger slot,
    /// which the newer one simply overwrites. Without that, an approval granted
    /// after one second would leave the row reading "needs you" for the rest of
    /// the 90 s window, which is worse than the blindness this replaced.
    func testLocalWorkRetractsALocalPermissionWaitImmediately() {
        let state = apply([
            event(.localTurnAwaitingPermission, source: .localStore, offset: 0),
            event(.localTurnActive, source: .localStore, offset: 1),
        ])
        XCTAssertEqual(projected(state, at: 2)?.activity, .working)
    }

    /// A hook is exact evidence, so it may retract the wait at any time.
    func testHookRetractsALocalPermissionWait() {
        let state = apply([
            event(.localTurnAwaitingPermission, source: .localStore, offset: 0),
            event(.stop(windowFocused: false), source: .hook, offset: 1),
        ])
        XCTAssertEqual(projected(state, at: 2)?.activity, .turnFinished)
    }

    /// G3 suppresses a local write that lands inside the hook freshness window.
    /// That is why the wait restates itself every 15 s: the restatement is what
    /// gets through once the hook has aged out.
    func testSuppressedPermissionWaitArrivesOnItsRestatement() {
        let suppressed = apply([
            event(.userPromptSubmit, source: .hook, offset: 0),
            event(.localTurnAwaitingPermission, source: .localStore, offset: 3),
        ])
        XCTAssertEqual(
            projected(suppressed, at: 4)?.activity, .working,
            "inside hook freshness the local write is held back")
        XCTAssertTrue(
            record(suppressed)?.history.entries.contains {
                $0.kind == HistoryKinds.suppressedProviderOverride
            } ?? false)

        let restated = apply([
            event(.userPromptSubmit, source: .hook, offset: 0),
            event(.localTurnAwaitingPermission, source: .localStore, offset: 3),
            event(.localTurnAwaitingPermission, source: .localStore, offset: 18),
        ])
        XCTAssertEqual(projected(restated, at: 19)?.activity, .needsInput(.permission))
    }

    /// Row 12: a hook that is newer simply wins.
    func testNewerHookOverridesLocalEvidence() {
        let state = apply([
            event(.localTurnActive, source: .localStore, offset: 0),
            event(.stop(windowFocused: false), source: .hook, offset: 1),
        ])
        XCTAssertEqual(projected(state, at: 2)?.activity, .turnFinished)
    }

    /// Row 13: an ended session stays ended.
    func testLocalEvidenceNeverResurrectsAnEndedSession() {
        let state = apply([
            event(.sessionStart, source: .hook, offset: 0),
            event(.sessionEnd, source: .hook, offset: 10),
            event(.localSessionObserved, source: .localStore, offset: 20),
            event(.localTurnActive, source: .localStore, offset: 21),
        ])
        XCTAssertEqual(projected(state, at: 22)?.lifecycle, .closed)
    }

    /// Row 14: the same observation twice is deduplicated by event id.
    func testRepeatedIdenticalObservationIsDeduplicated() {
        let repeated = event(.localTurnActive, source: .localStore, offset: 0, id: "local:fixed")
        let state = apply([repeated, repeated])
        XCTAssertEqual(state.appliedSequence, 1)
    }

    // MARK: Heartbeat is deliberately weak

    func testHeartbeatCannotCreateASession() {
        let state = apply([event(.localHeartbeat, source: .localStore, offset: 0)])
        XCTAssertNil(record(state)?.evidence.providerStatus)
    }

    func testHeartbeatDoesNotExtendANonWorkingStatus() {
        let state = apply([
            event(.stop(windowFocused: false), source: .hook, offset: 0),
            event(.localHeartbeat, source: .localStore, offset: 600),
        ])
        XCTAssertEqual(record(state)?.evidence.providerStatus?.observedAt, base)
    }

    func testOlderHeartbeatIsIgnored() {
        let state = apply([
            event(.userPromptSubmit, source: .hook, offset: 100),
            event(.localHeartbeat, source: .localStore, offset: 50),
        ])
        XCTAssertEqual(
            record(state)?.evidence.providerStatus?.observedAt,
            base.addingTimeInterval(100))
    }

    func testLocalKindsNeverWriteAttention() {
        for kind in [
            EventKind.localSessionObserved, .localTurnActive,
            .localTurnIdle, .localHeartbeat,
        ] {
            let state = apply([
                event(.notification(.permissionPrompt), source: .hook, offset: 0),
                event(kind, source: .localStore, offset: 45),
            ])
            XCTAssertEqual(
                record(state)?.evidence.attention?.source, .hook,
                "\(kind) must not touch attention")
        }
    }

    func testLocalSessionObservedCarriesProcessIdentityForReconciliation() {
        let observation = SessionObservation(
            key: key, cwd: "/repo", parentPID: 4242, processStartTimeMicros: 999)
        let state = Reducer.reduce(
            .empty,
            SessionEvent(
                eventID: "e1", schemaVersion: 1, source: .localStore,
                observedAt: base, receivedAt: base, observation: observation,
                kind: .localSessionObserved))
        XCTAssertEqual(
            record(state)?.identity.process,
            ProcessIdentity(pid: 4242, startTimeMicros: 999))
    }

    // MARK: Source-dependent decay

    func testLocalStoreStatusDecaysWithinNinetySeconds() {
        let state = apply([event(.localTurnActive, source: .localStore, offset: 0)])
        XCTAssertEqual(projected(state, at: 60)?.confidence, .heuristic)
        let aged = projected(state, at: 100)
        XCTAssertEqual(aged?.confidence, .unknown)
        // Fully expired evidence must not keep painting working/error: the
        // attention facet remains independent, so acknowledgement still works.
        XCTAssertEqual(aged?.activity, .unknown)
        XCTAssertEqual(aged?.lifecycle, .stale)
    }

    func testHookStatusKeepsTheGenerousWindowForProvidersWithoutAFileSource() {
        let state = apply([event(.userPromptSubmit, source: .hook, offset: 0)])
        XCTAssertEqual(projected(state, at: 100)?.confidence, .exact)
        XCTAssertEqual(projected(state, at: 700)?.confidence, .heuristic)
        let aged = projected(state, at: 1300)
        XCTAssertEqual(aged?.confidence, .unknown)
        XCTAssertEqual(aged?.activity, .unknown)
        XCTAssertEqual(aged?.lifecycle, .stale)
    }
}
