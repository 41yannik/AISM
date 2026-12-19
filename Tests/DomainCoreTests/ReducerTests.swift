import XCTest
@testable import DomainCore

final class ReducerTests: XCTestCase {

    let key = SessionKey(provider: "claude-code", providerSessionID: "s1")

    func hookEvent(
        _ kind: EventKind,
        id: String = UUID().uuidString,
        at seconds: TimeInterval = 1_000_000,
        cwd: String? = "/tmp/proj",
        source: EventSource = .hook,
        toolName: String? = nil
    ) -> SessionEvent {
        SessionEvent(
            eventID: id,
            schemaVersion: 1,
            source: source,
            observedAt: Date(timeIntervalSince1970: seconds),
            receivedAt: Date(timeIntervalSince1970: seconds + 0.1),
            observation: SessionObservation(key: key, cwd: cwd),
            kind: kind,
            toolName: toolName
        )
    }

    /// Applies events in order onto the empty state.
    func stateAfter(_ events: [SessionEvent]) -> MonitorState {
        events.reduce(MonitorState.empty) { Reducer.reduce($0, $1) }
    }

    func parentEvent(
        _ parent: String,
        id: String,
        at seconds: TimeInterval,
        confidence: EvidenceConfidence? = nil
    ) -> SessionEvent {
        var event = hookEvent(.metadataOnly, id: id, at: seconds)
        event.observation.parentSessionID = parent
        event.evidenceConfidence = confidence
        return event
    }

    /// Projects the record under test. The reference instant is the freshest
    /// evidence timestamp, so confidence is never decayed; lifecycle, activity,
    /// attention and the stamped timestamps are all clock-independent here, so
    /// this only changes the READ form, never the asserted values.
    func session(in state: MonitorState) -> EffectiveSession {
        let record = state.sessions[key.storageKey]!
        let now = record.evidence.providerStatus?.observedAt ?? record.evidence.metadata.lastObservedAt
        return SessionProjector.project(record, now: now)
    }

    // MARK: Task 4 tests

    func testSessionStartCreatesIdleSeenExactLiveSession() {
        let state = stateAfter([hookEvent(.sessionStart)])
        let s = session(in: state)
        XCTAssertEqual(s.activity, .idle)
        XCTAssertEqual(s.attention, .seen)
        XCTAssertEqual(s.confidence, .exact)
        XCTAssertEqual(s.lifecycle, .live)
        XCTAssertEqual(s.cwd, "/tmp/proj")
    }

    func testUserPromptSubmitSetsWorkingSeenExactLive() {
        let state = stateAfter([
            hookEvent(.sessionStart, at: 1_000_000),
            hookEvent(.userPromptSubmit, at: 1_000_010),
        ])
        let s = session(in: state)
        XCTAssertEqual(s.activity, .working)
        XCTAssertEqual(s.attention, .seen)
        XCTAssertEqual(s.confidence, .exact)
        XCTAssertEqual(s.lifecycle, .live)
        XCTAssertEqual(s.activityChangedAt, Date(timeIntervalSince1970: 1_000_010))
    }

    func testUserPromptSubmitWithoutSessionStartCreatesSession() {
        let state = stateAfter([hookEvent(.userPromptSubmit)])
        XCTAssertEqual(session(in: state).activity, .working)
    }

    func testDuplicateEventIDIsIgnored() {
        let first = hookEvent(.sessionStart, id: "dup", at: 1_000_000)
        let second = hookEvent(.userPromptSubmit, id: "dup", at: 1_000_010)
        let state = stateAfter([first, second])
        XCTAssertEqual(session(in: state).activity, .idle)
    }

    func testReduceIsIdempotentForIdenticalEvent() {
        let event = hookEvent(.userPromptSubmit)
        let once = Reducer.reduce(.empty, event)
        XCTAssertEqual(Reducer.reduce(once, event), once)
    }

    func testRecentEventIDsAreCapped() {
        var state = MonitorState.empty
        for index in 0..<600 {
            state = Reducer.reduce(state, hookEvent(.userPromptSubmit, id: "evt-\(index)"))
        }
        XCTAssertEqual(state.recentEventIDs.count, MonitorState.maxRecentEventIDs)
        XCTAssertEqual(state.recentEventIDs.last, "evt-599")
    }

    func testExternallyConstructedMaxSequenceDoesNotCrashReducer() {
        var state = MonitorState.empty
        state.appliedSequence = UInt64.max
        let reduced = Reducer.reduce(state, hookEvent(.userPromptSubmit, id: "max-sequence"))
        XCTAssertEqual(reduced.appliedSequence, UInt64.max)
        XCTAssertEqual(
            reduced.sessions[key.storageKey]?.evidence.providerStatus?.ingestSequence,
            UInt64.max
        )
    }

    func testCwdIsUpdatedFromObservation() {
        let state = stateAfter([
            hookEvent(.sessionStart, at: 1_000_000),
            hookEvent(.userPromptSubmit, at: 1_000_010, cwd: "/tmp/other"),
        ])
        XCTAssertEqual(session(in: state).cwd, "/tmp/other")
    }

    func testOlderExactParentLinkCannotReplaceNewerLink() {
        let state = stateAfter([
            parentEvent("root-a", id: "new", at: 1_000_100),
            parentEvent("root-b", id: "late-old", at: 1_000_090),
        ])
        let metadata = state.sessions[key.storageKey]?.evidence.metadata

        XCTAssertEqual(metadata?.parentSessionID, "root-a")
        XCTAssertFalse(metadata?.parentLinkConflicted ?? true)
    }

    func testHeuristicParentLinkCannotCreateOrReplaceExactLink() {
        let state = stateAfter([
            parentEvent(
                "weak-first", id: "weak-first", at: 1_000_000,
                confidence: .heuristic),
            parentEvent("root-a", id: "exact", at: 1_000_010),
            parentEvent(
                "weak-later", id: "weak-later", at: 1_000_020,
                confidence: .heuristic),
        ])
        let metadata = state.sessions[key.storageKey]?.evidence.metadata

        XCTAssertEqual(metadata?.parentSessionID, "root-a")
        XCTAssertEqual(metadata?.parentLink?.confidence, .exact)
    }

    func testDelayedExactParentLinkCannotCreateRelationship() {
        var delayed = parentEvent("root", id: "delayed", at: 100)
        delayed.receivedAt = delayed.observedAt.addingTimeInterval(11)

        let result = stateAfter([delayed])

        XCTAssertNil(result.sessions[key.storageKey]?.evidence.metadata.parentLink)
        XCTAssertNil(result.sessions[key.storageKey]?.evidence.metadata.parentSessionID)
    }

    func testNewerConflictingExactParentLinksFailClosedPermanently() {
        let state = stateAfter([
            parentEvent("root-a", id: "first", at: 1_000_000),
            parentEvent("root-b", id: "conflict", at: 1_000_010),
            parentEvent("root-a", id: "retry", at: 1_000_020),
        ])
        let metadata = state.sessions[key.storageKey]?.evidence.metadata

        XCTAssertNil(metadata?.parentSessionID)
        XCTAssertNil(metadata?.parentLink)
        XCTAssertTrue(metadata?.parentLinkConflicted ?? false)
    }

    func testNewerEvidenceForSameParentRefreshesLink() {
        let state = stateAfter([
            parentEvent("root-a", id: "first", at: 1_000_000),
            parentEvent("root-a", id: "refresh", at: 1_000_010),
        ])
        let link = state.sessions[key.storageKey]?.evidence.metadata.parentLink

        XCTAssertEqual(link?.parentSessionID, "root-a")
        XCTAssertEqual(link?.observedAt, Date(timeIntervalSince1970: 1_000_010))
        XCTAssertEqual(link?.ingestSequence, 2)
    }

    func testLocalRosterNeverErasesExactHookAncestry() {
        var hook = hookEvent(.sessionStart, id: "hook")
        hook.observation.parentPID = 4711
        hook.observation.processTree = [4711, 4700, 4600]

        var local = hookEvent(
            .localHeartbeat, id: "local", at: 1_000_001,
            source: .localStore)
        local.observation.parentPID = 4711
        local.observation.processTree = [4711]

        let state = stateAfter([hook, local])

        XCTAssertEqual(
            state.sessions[key.storageKey]?.evidence.metadata.processTree,
            [4711, 4700, 4600])
    }

    /// Liveness binds to processTree.first (agent), not parentPID, when they differ.
    /// Correlation still keeps the full ancestor chain in metadata.processTree.
    func testProcessIdentityUsesAgentFromProcessTreeFirst() {
        // parentPID=200 (e.g. intermediate host), processTree=[100,200,300]
        // with agent start 55 → identity.process.pid == 100.
        var event = hookEvent(.sessionStart, id: "agent-id")
        event.observation.parentPID = 200
        event.observation.processTree = [100, 200, 300]
        event.observation.processStartTimeMicros = 55

        let state = stateAfter([event])
        let record = state.sessions[key.storageKey]
        XCTAssertEqual(
            record?.identity.process,
            ProcessIdentity(pid: 100, startTimeMicros: 55))
        XCTAssertEqual(record?.evidence.metadata.parentPID, 200)
        XCTAssertEqual(record?.evidence.metadata.processTree, [100, 200, 300])
    }

    /// Compat: empty tree falls back to parentPID for process identity.
    func testProcessIdentityFallsBackToParentPIDWhenTreeEmpty() {
        var event = hookEvent(.sessionStart, id: "parent-only")
        event.observation.parentPID = 4242
        event.observation.processTree = []
        event.observation.processStartTimeMicros = 999

        let state = stateAfter([event])
        XCTAssertEqual(
            state.sessions[key.storageKey]?.identity.process,
            ProcessIdentity(pid: 4242, startTimeMicros: 999))
    }

    /// tree.first alone + start binds identity without requiring parentPID.
    func testProcessIdentityFromTreeFirstWithoutParentPID() {
        var event = hookEvent(.sessionStart, id: "tree-only")
        event.observation.parentPID = nil
        event.observation.processTree = [100]
        event.observation.processStartTimeMicros = 55

        let state = stateAfter([event])
        XCTAssertEqual(
            state.sessions[key.storageKey]?.identity.process,
            ProcessIdentity(pid: 100, startTimeMicros: 55))
        XCTAssertNil(state.sessions[key.storageKey]?.evidence.metadata.parentPID)
    }

    func testLocalRosterMayFillOrImproveMissingAncestry() {
        var initial = hookEvent(.sessionStart, id: "initial")
        initial.observation.processTree = []
        var short = hookEvent(
            .localHeartbeat, id: "short", at: 1_000_001,
            source: .localStore)
        short.observation.processTree = [4711]
        var richer = hookEvent(
            .localHeartbeat, id: "richer", at: 1_000_002,
            source: .localStore)
        richer.observation.processTree = [4711, 4700]

        let state = stateAfter([initial, short, richer])

        XCTAssertEqual(
            state.sessions[key.storageKey]?.evidence.metadata.processTree,
            [4711, 4700])
    }

    func testSessionStartOnExistingLiveSessionKeepsActivity() {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 1_000_000),
            hookEvent(.sessionStart, at: 1_000_010),
        ])
        XCTAssertEqual(session(in: state).activity, .working)
    }

    func testLateHookEventRefreshesMetadataButNeverRewindsActivity() {
        let state = stateAfter([
            hookEvent(.sessionStart, at: 1_000_100),
            hookEvent(.userPromptSubmit, at: 1_000_050, cwd: "/tmp/late-cwd"),
        ])
        let s = session(in: state)
        // The late userPromptSubmit must not rewind idle -> working ...
        XCTAssertEqual(s.activity, .idle)
        XCTAssertEqual(s.attention, .seen)
        // ... but its metadata still refreshes.
        XCTAssertEqual(s.cwd, "/tmp/late-cwd")
    }

    // MARK: Task 5 tests

    func testPermissionPromptSetsNeedsInputUnseen() {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 1_000_000),
            hookEvent(.notification(.permissionPrompt), at: 1_000_010),
        ])
        let s = session(in: state)
        XCTAssertEqual(s.activity, .needsInput(.permission))
        XCTAssertEqual(s.attention, .unseen)
        XCTAssertEqual(s.confidence, .exact)
    }

    func testAgentNeedsInputMapsToQuestion() {
        let state = stateAfter([hookEvent(.notification(.agentNeedsInput))])
        XCTAssertEqual(session(in: state).activity, .needsInput(.question))
    }

    func testElicitationDialogMapsToElicitation() {
        let state = stateAfter([hookEvent(.notification(.elicitationDialog))])
        XCTAssertEqual(session(in: state).activity, .needsInput(.elicitation))
    }

    func testIdlePromptOnWorkingSetsTurnFinishedUnseen() {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 1_000_000),
            hookEvent(.notification(.idlePrompt), at: 1_000_060),
        ])
        let s = session(in: state)
        XCTAssertEqual(s.activity, .turnFinished)
        XCTAssertEqual(s.attention, .unseen)
    }

    func testIdlePromptNeverOverridesNeedsInput() {
        let state = stateAfter([
            hookEvent(.notification(.permissionPrompt), at: 1_000_000),
            hookEvent(.notification(.idlePrompt), at: 1_000_060),
        ])
        XCTAssertEqual(session(in: state).activity, .needsInput(.permission))
        XCTAssertEqual(session(in: state).attention, .unseen)
    }

    func testAgentCompletedSetsTurnFinishedUnseen() {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 1_000_000),
            hookEvent(.notification(.agentCompleted), at: 1_000_060),
        ])
        let s = session(in: state)
        XCTAssertEqual(s.activity, .turnFinished)
        XCTAssertEqual(s.attention, .unseen)
    }

    func testUserPromptSubmitClearsNeedsInput() {
        let state = stateAfter([
            hookEvent(.notification(.permissionPrompt), at: 1_000_000),
            hookEvent(.userPromptSubmit, at: 1_000_010),
        ])
        let s = session(in: state)
        XCTAssertEqual(s.activity, .working)
        XCTAssertEqual(s.attention, .seen)
    }

    // MARK: toolCompleted resolves a permission prompt (Claude Code has no
    // dedicated resolution hook; see Reducer.swift's .toolCompleted case)

    func testInputResolvedClearsOnlyQuestionOrElicitation() {
        let question = stateAfter([
            hookEvent(.notification(.agentNeedsInput), at: 1_000_000),
            hookEvent(.inputResolved, at: 1_000_001),
        ])
        XCTAssertEqual(session(in: question).activity, .working)

        let permission = stateAfter([
            hookEvent(.notification(.permissionPrompt), at: 1_000_000),
            hookEvent(.inputResolved, at: 1_000_001),
        ])
        XCTAssertEqual(session(in: permission).activity, .needsInput(.permission))
    }

    func testToolCompletedWithMatchingToolNameClearsPermissionPromptToWorking() {
        let state = stateAfter([
            hookEvent(.notification(.permissionPrompt), at: 1_000_000, toolName: "Bash"),
            hookEvent(.toolCompleted, at: 1_000_005, toolName: "Bash"),
        ])
        let s = session(in: state)
        XCTAssertEqual(s.activity, .working)
        XCTAssertEqual(s.attention, .seen)
    }

    /// The false-negative guard: Claude Code can run tool calls in parallel
    /// batches, so an unrelated call finishing elsewhere must never clear a
    /// permission prompt that is genuinely still open for a different tool.
    func testToolCompletedWithDifferentToolNameNeverClearsPermissionPrompt() {
        let state = stateAfter([
            hookEvent(.notification(.permissionPrompt), at: 1_000_000, toolName: "Bash"),
            hookEvent(.toolCompleted, at: 1_000_005, toolName: "Read"),
        ])
        XCTAssertEqual(session(in: state).activity, .needsInput(.permission))
    }

    /// Missing correlation information must never be treated as a match.
    func testToolCompletedWithoutAToolNameNeverClearsPermissionPrompt() {
        let state = stateAfter([
            hookEvent(.notification(.permissionPrompt), at: 1_000_000, toolName: "Bash"),
            hookEvent(.toolCompleted, at: 1_000_005),
        ])
        XCTAssertEqual(session(in: state).activity, .needsInput(.permission))
    }

    /// toolCompleted can only CLEAR a pending prompt, never create or change
    /// activity by itself — otherwise every ordinary tool call would become a
    /// second, redundant way to write status.
    func testToolCompletedWithoutAPriorPermissionPromptDoesNotChangeActivity() {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 1_000_000),
            hookEvent(.toolCompleted, at: 1_000_005, toolName: "Bash"),
        ])
        XCTAssertEqual(session(in: state).activity, .working)
    }

    /// A parallel batch can have two different tools each waiting on their
    /// own permission prompt at once. Resolving one must not clear the
    /// other: the session stays needsInput until BOTH retire.
    func testTwoConcurrentPermissionPromptsBothMustRetireBeforeClearing() {
        let bothPending = stateAfter([
            hookEvent(.notification(.permissionPrompt), at: 1_000_000, toolName: "Bash"),
            hookEvent(.notification(.permissionPrompt), at: 1_000_001, toolName: "Write"),
        ])
        XCTAssertEqual(session(in: bothPending).activity, .needsInput(.permission))

        let onlyWriteResolved = stateAfter([
            hookEvent(.notification(.permissionPrompt), at: 1_000_000, toolName: "Bash"),
            hookEvent(.notification(.permissionPrompt), at: 1_000_001, toolName: "Write"),
            hookEvent(.toolCompleted, at: 1_000_005, toolName: "Write"),
        ])
        XCTAssertEqual(
            session(in: onlyWriteResolved).activity, .needsInput(.permission),
            "Bash is still pending; the session must not clear yet")

        let bothResolved = stateAfter([
            hookEvent(.notification(.permissionPrompt), at: 1_000_000, toolName: "Bash"),
            hookEvent(.notification(.permissionPrompt), at: 1_000_001, toolName: "Write"),
            hookEvent(.toolCompleted, at: 1_000_005, toolName: "Write"),
            hookEvent(.toolCompleted, at: 1_000_006, toolName: "Bash"),
        ])
        XCTAssertEqual(session(in: bothResolved).activity, .working)
    }

    func testIdlePromptOnTurnFinishedIsStable() {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 1_000_000),
            hookEvent(.notification(.agentCompleted), at: 1_000_060),
            hookEvent(.notification(.idlePrompt), at: 1_000_120),
        ])
        let s = session(in: state)
        // idle_prompt on an already-finished turn must not re-stamp it.
        XCTAssertEqual(s.activity, .turnFinished)
        XCTAssertEqual(s.attention, .unseen)
        XCTAssertEqual(s.activityChangedAt, Date(timeIntervalSince1970: 1_000_060))
    }

    // MARK: Task 6 tests

    func testStopUnfocusedSetsTurnFinishedUnseen() {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 1_000_000),
            hookEvent(.stop(windowFocused: false), at: 1_000_050),
        ])
        let s = session(in: state)
        XCTAssertEqual(s.activity, .turnFinished)
        XCTAssertEqual(s.attention, .unseen)
    }

    func testStopFocusedSetsSeen() {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 1_000_000),
            hookEvent(.stop(windowFocused: true), at: 1_000_050),
        ])
        XCTAssertEqual(session(in: state).attention, .seen)
    }

    func testStopClearsNeedsInput() {
        let state = stateAfter([
            hookEvent(.notification(.permissionPrompt), at: 1_000_000),
            hookEvent(.stop(windowFocused: false), at: 1_000_050),
        ])
        XCTAssertEqual(session(in: state).activity, .turnFinished)
    }

    func testStopFailureSetsErrorUnseen() {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 1_000_000),
            hookEvent(.stopFailure, at: 1_000_050),
        ])
        let s = session(in: state)
        XCTAssertEqual(s.activity, .error)
        XCTAssertEqual(s.attention, .unseen)
    }

    func testInterruptSetsActionableInterruptedState() {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 1_000_000),
            hookEvent(.turnInterrupted, at: 1_000_050),
        ])
        let s = session(in: state)
        XCTAssertEqual(s.activity, .needsInput(.interrupted))
        XCTAssertEqual(s.attention, .unseen)
    }

    func testLocalLimitSetsActionableSessionLimitState() {
        let state = stateAfter([
            hookEvent(.localTurnLimitReached, at: 1_000_050, source: .localStore)
        ])
        XCTAssertEqual(session(in: state).activity, .needsInput(.sessionLimit))
    }

    /// ESC in Claude Code sends no hook: the transcript ends the hook's `working`.
    func testALocalInterruptionEndsAHooksWorkingState() {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 1_000_010),
            hookEvent(.localTurnInterrupted, at: 1_000_050, source: .localStore),
        ])
        XCTAssertEqual(session(in: state).activity, .needsInput(.interrupted))
    }

    /// G5's second local blocker. For Grok this is the only channel there is:
    /// its hook contract has PermissionDenied but no PermissionRequest, so a
    /// pending approval is written down in a file or nowhere.
    func testLocalAwaitingPermissionSetsNeedsPermissionState() {
        let state = stateAfter([
            hookEvent(.localTurnAwaitingPermission, at: 1_000_050, source: .localStore)
        ])
        let s = session(in: state)
        XCTAssertEqual(s.activity, .needsInput(.permission))
        // G7: a file never claims exact knowledge.
        XCTAssertEqual(s.confidence, .heuristic)
    }

    /// G6: file evidence never raises a badge the user then has to dismiss.
    func testLocalAwaitingPermissionRaisesNoAttention() {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 1_000_000),
            hookEvent(.stop(windowFocused: true), at: 1_000_010),
            hookEvent(.localTurnAwaitingPermission, at: 1_000_050, source: .localStore),
        ])
        let s = session(in: state)
        XCTAssertEqual(s.activity, .needsInput(.permission))
        XCTAssertEqual(s.attention, .seen, "a focused stop marked it seen; a file may not undo that")
    }

    func testSessionEndClosesSession() {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 1_000_000),
            hookEvent(.sessionEnd, at: 1_000_050),
        ])
        let s = session(in: state)
        XCTAssertEqual(s.lifecycle, .closed)
        XCTAssertEqual(s.closedAt, Date(timeIntervalSince1970: 1_000_050))
    }

    func testExactSessionEndSupersedesNewerWeakLiveness() throws {
        for provider in ["claude-code", "codex", "antigravity"] {
            for source in [EventSource.system, .localStore] {
                let sessionKey = SessionKey(provider: provider, providerSessionID: "delayed-end")
                let events = [
                    hookEvent(.userPromptSubmit, at: 100),
                    hookEvent(.livenessConfirmed, at: 120, source: source), hookEvent(.sessionEnd, at: 110),
                ].map {
                    var event = $0
                    event.observation.key = sessionKey
                    return event
                }
                let record = try XCTUnwrap(stateAfter(events).sessions[sessionKey.storageKey])
                XCTAssertEqual(record.evidence.metadata.closedAt, Date(timeIntervalSince1970: 110))
                let now = Date(timeIntervalSince1970: 121)
                XCTAssertEqual(SessionProjector.projectLegacy(record, now: now).lifecycle, .closed)
                XCTAssertEqual(SessionProjector.project(record, now: now).lifecycle, .closed)
            }
        }
    }

    func testDelayedEndPreservesNewerAuthoritativeEvidenceOrClosure() throws {
        let submit = hookEvent(.userPromptSubmit, at: 100)
        let end = hookEvent(.sessionEnd, at: 110)
        for source in [EventSource.hook, .runtimeAPI, .openTelemetry] {
            let newer = hookEvent(.livenessConfirmed, at: 120, source: source)
            let record = try XCTUnwrap(stateAfter([submit, newer, end]).sessions[key.storageKey])
            XCTAssertEqual(record.evidence.liveness.assessment, .live)
            XCTAssertNil(record.evidence.metadata.closedAt)
        }
        let reconciled = hookEvent(.endedByReconciliation, at: 120, source: .system)
        let record = try XCTUnwrap(stateAfter([submit, reconciled, end]).sessions[key.storageKey])
        let closedAt = Date(timeIntervalSince1970: 120)
        XCTAssertEqual(record.evidence.liveness.assessment, .ended(reason: .reconciliation, at: closedAt))
        XCTAssertEqual(record.evidence.metadata.closedAt, closedAt)
    }

    func testHeuristicEndOnlyClosesWhenItsLivenessIsAccepted() throws {
        let submit = hookEvent(.userPromptSubmit, at: 100)
        let probe = hookEvent(.livenessConfirmed, at: 120, source: .system)
        var end = hookEvent(.sessionEnd, at: 110)
        end.evidenceConfidence = .heuristic
        let live = try XCTUnwrap(stateAfter([submit, probe, end]).sessions[key.storageKey])
        XCTAssertEqual(live.evidence.liveness.assessment, .live)
        XCTAssertNil(live.evidence.metadata.closedAt)
        let later = hookEvent(.sessionEnd, at: 130, source: .localStore)
        let closed = try XCTUnwrap(stateAfter([submit, probe, later]).sessions[key.storageKey])
        let closedAt = Date(timeIntervalSince1970: 130)
        XCTAssertEqual(closed.evidence.liveness.assessment, .ended(reason: .sessionEnd, at: closedAt))
        XCTAssertEqual(closed.evidence.metadata.closedAt, closedAt)
    }

    func testDelayedEndClearsProbeDoubtAndRejectsLateWeakLedgerWrites() throws {
        let events = [
            hookEvent(.userPromptSubmit, at: 100),
            hookEvent(.processUnconfirmed, at: 115, source: .system),
            hookEvent(.sessionEnd, at: 110),
            hookEvent(.livenessConfirmed, at: 120, source: .system),
        ]
        let record = try XCTUnwrap(stateAfter(events).sessions[key.storageKey])
        XCTAssertNil(record.evidence.liveness.processUnconfirmedSince)
        XCTAssertFalse(
            record.evidence.livenessLedger.values.contains {
                $0.observedAt > Date(timeIntervalSince1970: 110)
            })
        let now = Date(timeIntervalSince1970: 121)
        XCTAssertEqual(SessionProjector.project(record, now: now).lifecycle, .closed)
        XCTAssertEqual(SessionProjector.projectLegacy(record, now: now).lifecycle, .closed)
    }

    func testLiveEvidenceWinsAtTheSameReconciliationInstant() throws {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 400),
            hookEvent(.endedByReconciliation, at: 400, source: .system),
        ])
        let record = try XCTUnwrap(state.sessions[key.storageKey])
        XCTAssertEqual(record.evidence.liveness.assessment, .live)
        XCTAssertNil(record.evidence.metadata.closedAt)
    }

    func testLateReconciliationCannotMarkANewerTurnClosed() throws {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 400),
            hookEvent(.endedByReconciliation, at: 390, source: .system),
        ])
        let record = try XCTUnwrap(state.sessions[key.storageKey])
        XCTAssertEqual(record.evidence.liveness.assessment, .live)
        XCTAssertNil(record.evidence.metadata.closedAt)
    }

    func testSessionStartReactivatesClosedSession() {
        let state = stateAfter([
            hookEvent(.sessionEnd, at: 1_000_000),
            hookEvent(.sessionStart, at: 1_000_100),
        ])
        let s = session(in: state)
        XCTAssertEqual(s.lifecycle, .live)
        XCTAssertNil(s.closedAt)
        XCTAssertEqual(s.activity, .idle)
    }

    func testLateSessionEndDoesNotCloseNewerLiveSession() {
        let state = stateAfter([
            hookEvent(.sessionStart, at: 1_000_100),
            hookEvent(.sessionEnd, at: 1_000_050, cwd: "/tmp/late-end"),
        ])
        let s = session(in: state)
        XCTAssertEqual(s.lifecycle, .live)
        XCTAssertNil(s.closedAt)
        XCTAssertEqual(s.cwd, "/tmp/late-end", "late hooks may still enrich metadata")
    }

    func testReconciledSessionRejectsLateOrWeakStartWithoutPartialReopen() throws {
        let closed = stateAfter([
            hookEvent(.userPromptSubmit, at: 100),
            hookEvent(.endedByReconciliation, at: 200, source: .system),
        ])
        let original = try XCTUnwrap(closed.sessions[key.storageKey])
        var heuristic = hookEvent(.sessionStart, at: 220)
        heuristic.evidenceConfidence = .heuristic
        for start in [
            hookEvent(.sessionStart, at: 150),
            hookEvent(.sessionStart, at: 210, source: .localStore), heuristic,
        ] {
            let after = try XCTUnwrap(Reducer.reduce(closed, start).sessions[key.storageKey])
            XCTAssertEqual(after.evidence.metadata.closedAt, original.evidence.metadata.closedAt)
            XCTAssertEqual(after.evidence.providerStatus, original.evidence.providerStatus)
            XCTAssertEqual(after.evidence.liveness, original.evidence.liveness)
        }
        let rejected = Reducer.reduce(closed, heuristic)
        let reopened = Reducer.reduce(rejected, hookEvent(.sessionStart, at: 215))
        XCTAssertNil(reopened.sessions[key.storageKey]?.evidence.metadata.closedAt)
        XCTAssertEqual(reopened.sessions[key.storageKey]?.evidence.liveness.assessment, .live)
    }

    func testFreshHookReopensSameSessionAcrossProvidersAndRejectsLateEnd() throws {
        for provider in ["antigravity", "codex", "claude-code", "grok", "qwen-code", "opencode", "gemini-cli", "kimi-code"] {
            let sessionKey = SessionKey(provider: provider, providerSessionID: "resume")
            func send(_ kind: EventKind, _ stamp: TimeInterval, _ pid: Int32) -> SessionEvent {
                var event = hookEvent(kind, at: stamp)
                event.observation = SessionObservation(
                    key: sessionKey, parentPID: pid, processTree: [pid],
                    processStartTimeMicros: Int64(pid) * 1_000_000)
                return event
            }
            let state = stateAfter([
                send(.sessionStart, 100, 10), send(.userPromptSubmit, 101, 10),
                send(.sessionEnd, 110, 10), send(.sessionStart, 120, 20),
                send(.userPromptSubmit, 122, 20), send(.sessionEnd, 111, 10),
            ])
            let record = try XCTUnwrap(state.sessions[sessionKey.storageKey])
            XCTAssertEqual(record.identity.process?.pid, 20, provider)
            XCTAssertNil(record.evidence.metadata.closedAt, provider)
            let now = Date(timeIntervalSince1970: 123)
            for session in [
                SessionProjector.projectLegacy(record, now: now),
                SessionProjector.project(record, now: now),
            ] {
                XCTAssertEqual(session.activity, .working, provider)
                XCTAssertEqual(session.lifecycle, .live, provider)
                XCTAssertTrue(SessionSort.shouldPresent(session, now: now), provider)
            }
        }
    }

    func testLateSessionStartDoesNotReopenNewerClosedSession() {
        let state = stateAfter([
            hookEvent(.sessionEnd, at: 1_000_100),
            hookEvent(.sessionStart, at: 1_000_050, cwd: "/tmp/late-start"),
        ])
        let s = session(in: state)
        XCTAssertEqual(s.lifecycle, .closed)
        XCTAssertEqual(s.closedAt, Date(timeIntervalSince1970: 1_000_100))
        XCTAssertEqual(s.cwd, "/tmp/late-start", "late hooks may still enrich metadata")
    }

    func testMarkSeenChangesAttentionOnly() {
        let before = stateAfter([hookEvent(.stop(windowFocused: false), at: 1_000_000)])
        let seenEvent = hookEvent(.markSeen, at: 1_000_100, source: .ui)
        let after = Reducer.reduce(before, seenEvent)
        let s = session(in: after)
        XCTAssertEqual(s.attention, .seen)
        XCTAssertEqual(s.activity, .turnFinished)
        XCTAssertEqual(s.activityChangedAt, Date(timeIntervalSince1970: 1_000_000))
    }

    func testMarkStaleOnLiveSetsStale() {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 1_000_000),
            hookEvent(.markStale(reason: "reconciliation"), at: 1_000_100, source: .system),
        ])
        let s = session(in: state)
        XCTAssertEqual(s.lifecycle, .stale)
        XCTAssertEqual(s.activity, .working)
    }

    func testMarkStaleDoesNotReopenClosedSession() {
        let state = stateAfter([
            hookEvent(.sessionEnd, at: 1_000_000),
            hookEvent(.markStale(reason: "reconciliation"), at: 1_000_100, source: .system),
        ])
        XCTAssertEqual(session(in: state).lifecycle, .closed)
    }

    func testFreshHookEventRevivesStaleSession() {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 1_000_000),
            hookEvent(.markStale(reason: "wake"), at: 1_000_100, source: .system),
            hookEvent(.userPromptSubmit, at: 1_000_200),
        ])
        XCTAssertEqual(session(in: state).lifecycle, .live)
    }

    func testMetadataOnlyKeepsActivityButRevivesStale() {
        let state = stateAfter([
            hookEvent(.notification(.permissionPrompt), at: 1_000_000),
            hookEvent(.markStale(reason: "wake"), at: 1_000_100, source: .system),
            hookEvent(.metadataOnly, at: 1_000_200, cwd: "/tmp/new-cwd"),
        ])
        let s = session(in: state)
        XCTAssertEqual(s.activity, .needsInput(.permission))
        XCTAssertEqual(s.lifecycle, .live)
        XCTAssertEqual(s.cwd, "/tmp/new-cwd")
    }

    func testLateMetadataOnlyDoesNotReviveStaleSession() {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 1_000_100),
            hookEvent(.markStale(reason: "wake"), at: 1_000_200, source: .system),
            hookEvent(.metadataOnly, at: 1_000_050, cwd: "/tmp/late-metadata"),
        ])
        let s = session(in: state)
        XCTAssertEqual(s.lifecycle, .stale)
        XCTAssertEqual(s.cwd, "/tmp/late-metadata", "late hooks may still enrich metadata")
    }

    func testLateHookEventDoesNotRewindActivity() {
        let state = stateAfter([
            hookEvent(.stop(windowFocused: false), at: 1_000_100),
            hookEvent(.userPromptSubmit, at: 1_000_000),  // delayed delivery
        ])
        XCTAssertEqual(session(in: state).activity, .turnFinished)
    }

    func testPurgingClosedRemovesOnlyOldClosedSessions() {
        let state = stateAfter([
            hookEvent(.sessionEnd, at: 1_000_000)
        ])
        let kept = Reducer.purgingClosed(state, before: Date(timeIntervalSince1970: 999_000))
        XCTAssertNotNil(kept.sessions[key.storageKey])
        let purged = Reducer.purgingClosed(state, before: Date(timeIntervalSince1970: 1_000_001))
        XCTAssertNil(purged.sessions[key.storageKey])
    }

    func testPurgingClosedKeepsLiveSessionsForever() {
        let state = stateAfter([hookEvent(.userPromptSubmit, at: 0)])
        let purged = Reducer.purgingClosed(state, before: Date(timeIntervalSince1970: 2_000_000))
        XCTAssertNotNil(purged.sessions[key.storageKey])
    }

    func testMarkingAllLiveStale() {
        let at = Date(timeIntervalSince1970: 1_000_100)
        let state = stateAfter([hookEvent(.userPromptSubmit, at: 1_000_000)])
        let stale = Reducer.markingAllLiveStale(state, at: at)
        XCTAssertEqual(session(in: stale).lifecycle, .stale)
        let closed = stateAfter([hookEvent(.sessionEnd, at: 1_000_000)])
        XCTAssertEqual(session(in: Reducer.markingAllLiveStale(closed, at: at)).lifecycle, .closed)
    }

    func testRecoveryMarkerOutranksAFutureClampedLiveWitnessAtTheSameInstant() {
        // The hook event is stamped ahead of the restore clock (a clock step
        // between the last event and relaunch). The clamp moves it to the load
        // time; the recovery marker lands on that same instant and must win.
        let loadTime = Date(timeIntervalSince1970: 1_000_100)
        let state = stateAfter([hookEvent(.userPromptSubmit, at: 1_000_500)])
        let restored = Reducer.markingAllLiveStale(
            Reducer.clampingFutureEvidence(state, to: loadTime), at: loadTime)
        let record = restored.sessions.values.first!
        let highest = record.evidence.livenessLedger.values.map(\.ingestSequence).max() ?? 0
        let marker = record.evidence.liveness.sensorEvidence.sensor.storageKey
        XCTAssertEqual(record.evidence.livenessLedger[marker]?.ingestSequence, highest)
        XCTAssertEqual(session(in: restored).lifecycle, .stale)
    }

    func testIdlePromptRevivesStaleNeedsInputSession() {
        let state = stateAfter([
            hookEvent(.notification(.permissionPrompt), at: 1_000_000),
            hookEvent(.markStale(reason: "wake"), at: 1_000_100, source: .system),
            hookEvent(.notification(.idlePrompt), at: 1_000_200),
        ])
        let s = session(in: state)
        // idle_prompt is fresh hook data: it revives liveness ...
        XCTAssertEqual(s.lifecycle, .live)
        // ... but the pending needsInput still survives.
        XCTAssertEqual(s.activity, .needsInput(.permission))
    }

    func testNonHookEventDoesNotBlockLaterFreshHook() {
        let state = stateAfter([
            hookEvent(.userPromptSubmit, at: 1_000_000),
            hookEvent(.markStale(reason: "wake"), at: 1_000_100, source: .system),
            hookEvent(.stop(windowFocused: false), at: 1_000_050),  // fresh hook, out of order vs the .system event
        ])
        let s = session(in: state)
        // The .system markStale must not advance the hook clock, so this Stop
        // (newer than the last hook at t=1_000_000) is applied, not dropped.
        XCTAssertEqual(s.activity, .turnFinished)
        XCTAssertEqual(
            s.lifecycle, .stale,
            "an out-of-order hook before the wake cannot reconfirm post-wake liveness")
    }

    // MARK: firstPromptAt

    func testSessionStartAloneLeavesFirstPromptUnset() {
        let state = stateAfter([hookEvent(.sessionStart)])

        XCTAssertNil(session(in: state).firstPromptAt)
    }

    func testFirstPromptIsStampedAtTheFirstSubmission() {
        let state = stateAfter([
            hookEvent(.sessionStart, at: 1_000_000),
            hookEvent(.userPromptSubmit, at: 1_000_030),
        ])

        XCTAssertEqual(
            session(in: state).firstPromptAt, Date(timeIntervalSince1970: 1_000_030))
    }

    func testFirstPromptNeverMovesAfterItIsSet() {
        let state = stateAfter([
            hookEvent(.sessionStart, at: 1_000_000),
            hookEvent(.userPromptSubmit, at: 1_000_030),
            hookEvent(.stop(windowFocused: false), at: 1_000_060),
            hookEvent(.userPromptSubmit, at: 1_000_090),
        ])

        XCTAssertEqual(
            session(in: state).firstPromptAt, Date(timeIntervalSince1970: 1_000_030))
    }

    /// Gemini has no prompt hook and a session recovered mid-turn never replays
    /// one, so any evidence of real work has to stamp it too.
    func testWorkWithoutAPromptHookAlsoStampsFirstPrompt() {
        let state = stateAfter([
            hookEvent(.sessionStart, at: 1_000_000),
            hookEvent(.notification(.permissionPrompt), at: 1_000_020),
        ])

        XCTAssertEqual(
            session(in: state).firstPromptAt, Date(timeIntervalSince1970: 1_000_020))
    }
}
