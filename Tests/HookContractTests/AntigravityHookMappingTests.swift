import XCTest
import DomainCore
import HookContract

/// Task A: the relay `--hook-event` flag fills an event name a payload does not
/// carry (Antigravity fires hooks without one) and never overrides a name the
/// payload states itself.
///
/// Task B: the Antigravity-specific mapping. Native payloads carry
/// `conversationId`, list their workspace in `workspacePaths`, name tools in
/// `toolCall.name`, and prove a stop with `fullyIdle` plus `terminationReason`.
/// The prompt, tool arguments, transcript path and error text never reach the
/// wire.
final class AntigravityHookMappingTests: XCTestCase {
    private let observed = Date(timeIntervalSince1970: 1_700_000_000)

    private func wire(
        _ json: String, declared: String? = nil
    ) throws -> HookContract.WireEvent {
        try HookEventMapper.wireEvent(
            hookJSON: Data(json.utf8), provider: "antigravity", eventID: "e1",
            observedAt: observed, tty: nil, parentPID: nil, processTree: [],
            declaredHookEvent: declared)
    }

    private func encoded(_ wire: HookContract.WireEvent) throws -> String {
        String(decoding: try JSONEncoder().encode(wire), as: UTF8.self)
    }

    // MARK: Task A: the declared hook event

    func testDeclaredEventFillsAnAbsentName() throws {
        let filled = try wire(#"{"conversationId":"ag-1"}"#, declared: "SessionStart")
        XCTAssertEqual(filled.hookEventName, "SessionStart")
    }

    /// The flag exists for a native payload that carries no name. A payload
    /// without `conversationId` is not native, so the flag is ignored and the
    /// missing name is invalid input, not a guess.
    func testDeclaredEventIsIgnoredForANonNativePayload() {
        XCTAssertThrowsError(try wire(#"{"session_id":"ag-1"}"#, declared: "SessionStart"))
    }

    func testDeclaredEventNeverOverridesAPresentOne() {
        XCTAssertThrowsError(
            try wire(
                #"{"conversationId":"ag-1","hook_event_name":"SessionStart"}"#, declared: "Stop"))
    }

    func testUnknownDeclaredEventIsIgnored() {
        // Neither a payload name nor a valid flag: invalid input, not a guess.
        XCTAssertThrowsError(try wire(#"{"conversationId":"ag-1"}"#, declared: "NotARealEvent"))
    }

    func testDeclaredEventMatchingAPresentNameAgrees() throws {
        let named = try wire(
            #"{"conversationId":"ag-1","hook_event_name":"SessionStart"}"#, declared: "SessionStart")
        XCTAssertEqual(named.hookEventName, "SessionStart")
    }

    /// Antigravity accepts camelCase `hookEventName` and rejects conflicts with
    /// snake_case `hook_event_name` or `--hook-event`.
    func testCamelCaseEventAliasIsAcceptedAndCheckedForConflicts() throws {
        let camel = try wire(
            #"{"conversationId":"ag-1","hookEventName":"SessionStart"}"#,
            declared: "SessionStart")
        XCTAssertEqual(camel.hookEventName, "SessionStart")

        let standalone = try wire(
            #"{"conversationId":"ag-1","hookEventName":"PreInvocation"}"#, declared: nil)
        XCTAssertEqual(standalone.hookEventName, "UserPromptSubmit")

        XCTAssertThrowsError(
            try wire(
                #"{"hook_event_name":"Stop","hookEventName":"SessionStart","session_id":"ag-1"}"#))
        XCTAssertThrowsError(
            try wire(
                #"{"conversationId":"ag-1","hookEventName":"Stop"}"#, declared: "SessionStart"))
    }

    /// A key that is present but not a string must never be treated as absent,
    /// or the flag would manufacture an event out of a malformed payload. The
    /// payloads are native, so the flag is otherwise eligible: only the
    /// malformed name refuses the fill.
    func testPresentNonStringEventNameIsNotFilledByTheFlag() {
        let payloads = [
            #"{"conversationId":"ag-1","hook_event_name":123}"#,
            #"{"conversationId":"ag-1","hook_event_name":null}"#,
            #"{"conversationId":"ag-1","hook_event_name":["Stop"]}"#,
            #"{"conversationId":"ag-1","hookEventName":123}"#,
        ]
        for payload in payloads {
            XCTAssertThrowsError(try wire(payload, declared: "SessionStart"), payload)
        }
    }

    // MARK: Task B: native lifecycle

    func testNativeSessionStartCarriesConversationAndSingleWorkspace() throws {
        let payload = """
            {"conversationId":"ag-1","workspacePaths":["/tmp/work"],"transcriptPath":"PRIVATE_CANARY"}
            """
        let mapped = try wire(payload, declared: "SessionStart")
        XCTAssertEqual(mapped.hookEventName, "SessionStart")
        XCTAssertEqual(mapped.providerSessionID, "ag-1")
        XCTAssertEqual(mapped.workspaceRoot, "/tmp/work")
        XCTAssertFalse(try encoded(mapped).contains("PRIVATE_CANARY"))
    }

    func testTwoWorkspacePathsLeaveTheWorkspaceEmpty() throws {
        let mapped = try wire(
            #"{"conversationId":"ag-1","workspacePaths":["/a","/b"]}"#, declared: "SessionStart")
        XCTAssertNil(mapped.workspaceRoot)
    }

    func testDeclaredPreInvocationBecomesUserPromptSubmit() throws {
        let mapped = try wire(
            #"{"conversationId":"ag-1","workspacePaths":["/tmp/work"]}"#,
            declared: "PreInvocation")
        XCTAssertEqual(mapped.hookEventName, "UserPromptSubmit")
    }

    /// A question waits for an answer, not an approval. It is classified by the
    /// tool name alone: a `message` that mentions permission must not turn it
    /// into a permission prompt, and the message text never reaches the wire.
    func testPreToolUseAskQuestionIsAnInputWaitNotAPermission() throws {
        let payload = """
            {"conversationId":"ag-1","message":"permission PRIVATE_CANARY",\
            "toolCall":{"name":"ask_question","args":{"q":"PRIVATE_CANARY"}}}
            """
        let mapped = try wire(payload, declared: "PreToolUse")
        XCTAssertEqual(mapped.hookEventName, "Notification")
        XCTAssertEqual(mapped.notificationType, NotificationKind.agentNeedsInput.rawValue)
        XCTAssertEqual(mapped.toolName, "ask_question")
        XCTAssertFalse(try encoded(mapped).contains("PRIVATE_CANARY"))
    }

    func testPreToolUseAskPermissionIsAPermissionRequest() throws {
        let payload = """
            {"conversationId":"ag-1","toolCall":{"name":"ask_permission","args":{"q":"PRIVATE_CANARY"}}}
            """
        let mapped = try wire(payload, declared: "PreToolUse")
        XCTAssertEqual(mapped.hookEventName, "PermissionRequest")
        XCTAssertNil(mapped.notificationType)
        XCTAssertEqual(mapped.toolName, "ask_permission")
        XCTAssertFalse(try encoded(mapped).contains("PRIVATE_CANARY"))
    }

    func testPostToolUseAskQuestionResolvesTheInputWait() throws {
        let payload = #"{"conversationId":"ag-1","toolCall":{"name":"ask_question"}}"#
        let mapped = try wire(payload, declared: "PostToolUse")
        XCTAssertEqual(mapped.hookEventName, "InputResult")
        XCTAssertEqual(mapped.toolName, "ask_question")
    }

    /// The question opens a question wait and its PostToolUse closes it again.
    /// A question that only a permission resolution could clear would stay
    /// painted for the rest of the turn.
    func testAQuestionOpensAndClosesAQuestionWaitInTheReducer() throws {
        var state = MonitorState.empty
        let key = SessionKey(provider: "antigravity", providerSessionID: "ag-1")
        let steps: [(String, String, InputReason?)] = [
            (#"{"conversationId":"ag-1","toolCall":{"name":"ask_question"}}"#, "PreToolUse", .question),
            (#"{"conversationId":"ag-1","toolCall":{"name":"ask_question"}}"#, "PostToolUse", nil),
        ]
        for (index, step) in steps.enumerated() {
            let at = observed.addingTimeInterval(Double(index))
            let mapped = try HookEventMapper.wireEvent(
                hookJSON: Data(step.0.utf8), provider: "antigravity", eventID: "e\(index)",
                observedAt: at, tty: nil, parentPID: nil, processTree: [],
                declaredHookEvent: step.1)
            state = Reducer.reduce(state, try HookEventMapper.sessionEvent(from: mapped, receivedAt: at))
            let activity = try XCTUnwrap(state.sessions[key.storageKey]).evidence.providerStatus?.activity
            if let reason = step.2 {
                XCTAssertEqual(activity, .needsInput(reason), step.1)
            } else {
                XCTAssertEqual(activity, .working, step.1)
            }
        }
    }

    func testPreToolUseWithAnyOtherToolIsDropped() {
        let payload = """
            {"conversationId":"ag-1","toolCall":{"name":"run_command","args":{"cmd":"PRIVATE_CANARY"}}}
            """
        XCTAssertThrowsError(try wire(payload, declared: "PreToolUse"))
    }

    func testPostToolUseAskPermissionKeepsTheHookNameAndTool() throws {
        let payload = #"{"conversationId":"ag-1","toolCall":{"name":"ask_permission"}}"#
        let mapped = try wire(payload, declared: "PostToolUse")
        XCTAssertEqual(mapped.hookEventName, "PostToolUse")
        XCTAssertEqual(mapped.toolName, "ask_permission")
    }

    func testPostToolUseWithAnyOtherToolIsDropped() {
        XCTAssertThrowsError(
            try wire(
                #"{"conversationId":"ag-1","toolCall":{"name":"write_file"}}"#, declared: "PostToolUse"))
    }

    func testNotifyUserOnlyMapsWhenBlockedOnUserIsJSONTrueAndNeverLeaksText() throws {
        let blocking = """
            {"conversationId":"ag-1","toolCall":{"name":"notify_user","args":{"BlockedOnUser":true,"Message":"PRIVATE_CANARY"}}}
            """
        let pre = try wire(blocking, declared: "PreToolUse")
        XCTAssertEqual(pre.hookEventName, "Notification")
        XCTAssertEqual(pre.notificationType, NotificationKind.agentNeedsInput.rawValue)
        XCTAssertEqual(pre.toolName, "notify_user")
        XCTAssertFalse(try encoded(pre).contains("PRIVATE_CANARY"))

        let post = try wire(blocking, declared: "PostToolUse")
        XCTAssertEqual(post.hookEventName, "InputResult")
        XCTAssertEqual(post.toolName, "notify_user")
        XCTAssertFalse(try encoded(post).contains("PRIVATE_CANARY"))

        for nonBlocking in [
            #"{"conversationId":"ag-1","toolCall":{"name":"notify_user","args":{"BlockedOnUser":false}}}"#,
            #"{"conversationId":"ag-1","toolCall":{"name":"notify_user","args":{"BlockedOnUser":1}}}"#,
            #"{"conversationId":"ag-1","toolCall":{"name":"notify_user","args":{"BlockedOnUser":"true"}}}"#,
            #"{"conversationId":"ag-1","toolCall":{"name":"notify_user","args":{}}}"#,
            #"{"conversationId":"ag-1","toolCall":{"name":"notify_user"}}"#,
        ] {
            XCTAssertThrowsError(try wire(nonBlocking, declared: "PreToolUse"), nonBlocking)
            XCTAssertThrowsError(try wire(nonBlocking, declared: "PostToolUse"), nonBlocking)
        }
    }

    // MARK: Task B: the native stop gate

    func testNativeStopSupportsAllExecutorTerminationReasons() throws {
        for reason in ["NO_TOOL_CALL", "TERMINAL_STEP_TYPE", "INJECTED_RESPONSE", "model_stop"] {
            let idle = try wire(
                #"{"conversationId":"ag-1","fullyIdle":true,"terminationReason":"\#(reason)"}"#,
                declared: "Stop")
            XCTAssertEqual(idle.hookEventName, "Stop", reason)

            let busyBackground = try wire(
                #"{"conversationId":"ag-1","fullyIdle":false,"terminationReason":"\#(reason)"}"#,
                declared: "Stop")
            XCTAssertEqual(busyBackground.hookEventName, "StatusUnknown", reason)
            let sessionEvent = try HookEventMapper.sessionEvent(
                from: busyBackground, receivedAt: observed)
            XCTAssertEqual(sessionEvent.kind, .providerStatusUnknown, reason)
        }

        for reason in ["ERROR", "error"] {
            let failed = try wire(
                #"{"conversationId":"ag-1","fullyIdle":true,"terminationReason":"\#(reason)"}"#,
                declared: "Stop")
            XCTAssertEqual(failed.hookEventName, "StopFailure", "\(reason)/true")
            let failedWithBackground = try wire(
                #"{"conversationId":"ag-1","fullyIdle":false,"terminationReason":"\#(reason)"}"#,
                declared: "Stop")
            XCTAssertEqual(failedWithBackground.hookEventName, "StatusUnknown", "\(reason)/false")
        }

        let canceled = try wire(
            #"{"conversationId":"ag-1","fullyIdle":false,"terminationReason":"USER_CANCELED"}"#,
            declared: "Stop")
        XCTAssertEqual(canceled.hookEventName, "Interrupt")

        for idle in ["true", "false"] {
            let customHook = try wire(
                #"{"conversationId":"ag-1","fullyIdle":\#(idle),"terminationReason":"TERMINAL_CUSTOM_HOOK"}"#,
                declared: "Stop")
            XCTAssertEqual(customHook.hookEventName, "StatusUnknown", "TERMINAL_CUSTOM_HOOK/\(idle)")
        }

        for reason in ["MAX_INVOCATIONS", "MAX_FORCED_INVOCATIONS", "MAX_TOKEN_BUDGET_EXCEEDED"] {
            let unknown = try wire(
                #"{"conversationId":"ag-1","fullyIdle":true,"terminationReason":"\#(reason)"}"#,
                declared: "Stop")
            XCTAssertEqual(unknown.hookEventName, "StatusUnknown", reason)
        }

        XCTAssertThrowsError(
            try wire(
                #"{"conversationId":"ag-1","fullyIdle":true,"terminationReason":"paused"}"#,
                declared: "Stop"))
    }

    /// `fullyIdle` must be a JSON boolean. Foundation bridges `1` through
    /// `NSNumber`, so a numeric idle flag would otherwise pass the gate.
    func testNativeStopRejectsANonBooleanFullyIdle() {
        for payload in [
            #"{"conversationId":"ag-1","fullyIdle":1,"terminationReason":"model_stop"}"#,
            #"{"conversationId":"ag-1","fullyIdle":0,"terminationReason":"model_stop"}"#,
            #"{"conversationId":"ag-1","fullyIdle":null,"terminationReason":"model_stop"}"#,
            #"{"conversationId":"ag-1","terminationReason":"model_stop"}"#,
            #"{"conversationId":"ag-1","fullyIdle":"true","terminationReason":"model_stop"}"#,
        ] {
            XCTAssertThrowsError(try wire(payload, declared: "Stop"), payload)
        }
    }

    func testNativeStopErrorBecomesStopFailureWithoutTheErrorText() throws {
        let payload = """
            {"conversationId":"ag-1","fullyIdle":true,"terminationReason":"error","error":"PRIVATE_CANARY"}
            """
        let failed = try wire(payload, declared: "Stop")
        XCTAssertEqual(failed.hookEventName, "StopFailure")
        XCTAssertFalse(try encoded(failed).contains("PRIVATE_CANARY"))
    }

    /// `aism emit --event finished` sends `hook_event_name` and `session_id`
    /// with no `conversationId`. It must not go through the native stop gate.
    func testEmitShapedPayloadKeepsTheSharedStopPath() throws {
        let mapped = try wire(
            #"{"hook_event_name":"Stop","session_id":"matrix-primary"}"#, declared: nil)
        XCTAssertEqual(mapped.hookEventName, "Stop")
        XCTAssertEqual(mapped.providerSessionID, "matrix-primary")
    }

    func testModelNameNormalizesOnLifecycleEventsAndIgnoresAuto() throws {
        let start = try wire(
            #"{"conversationId":"ag-1","workspacePaths":["/tmp/work"],"modelName":"claude-sonnet-4-5"}"#,
            declared: "SessionStart")
        XCTAssertEqual(start.modelVendor, "anthropic")
        XCTAssertEqual(start.modelID, "claude-sonnet-4-5")

        let pre = try wire(
            #"{"conversationId":"ag-1","modelName":"gemini-3-pro"}"#,
            declared: "PreInvocation")
        XCTAssertEqual(pre.modelVendor, "google")
        XCTAssertEqual(pre.modelID, "gemini-3-pro")

        let stop = try wire(
            #"{"conversationId":"ag-1","fullyIdle":true,"terminationReason":"NO_TOOL_CALL","modelName":"gemini-3-flash"}"#,
            declared: "Stop")
        XCTAssertEqual(stop.modelVendor, "google")
        XCTAssertEqual(stop.modelID, "gemini-3-flash")

        let autoModel = try wire(
            #"{"conversationId":"ag-1","modelName":"auto"}"#, declared: "SessionStart")
        XCTAssertNil(autoModel.modelVendor)
        XCTAssertNil(autoModel.modelID)

        let unknownModel = try wire(
            #"{"conversationId":"ag-1","modelName":"PRIVATE_CANARY"}"#, declared: "SessionStart")
        XCTAssertNil(unknownModel.modelID)
        XCTAssertFalse(try encoded(unknownModel).contains("PRIVATE_CANARY"))
    }

    func testSingleWorkspacePathWinsOverConfigCWDFallback() throws {
        let mapped = try HookEventMapper.wireEvent(
            hookJSON: Data(
                #"{"conversationId":"ag-1","cwd":"/Users/u/.gemini/config","workspacePaths":["/Users/u/Developer/Repo"]}"#
                    .utf8),
            provider: "antigravity",
            eventID: "e-ws",
            observedAt: observed,
            workspaceRoot: "/Users/u/.gemini/config",
            tty: nil, parentPID: nil, processTree: [],
            declaredHookEvent: "SessionStart")
        XCTAssertEqual(mapped.workspaceRoot, "/Users/u/Developer/Repo")
    }

    /// An emit-shaped payload keeps the shared `workspace_root` path; only a
    /// native payload uses `workspacePaths`.
    func testEmitShapedPayloadKeepsTheSharedWorkspaceRoot() throws {
        let mapped = try wire(
            #"{"hook_event_name":"Stop","session_id":"ag-1","workspace_root":"/tmp/work"}"#,
            declared: nil)
        XCTAssertEqual(mapped.workspaceRoot, "/tmp/work")
    }

    func testADisagreeingSessionIdIsInvalid() {
        XCTAssertThrowsError(
            try wire(
                #"{"conversationId":"ag-1","session_id":"other"}"#, declared: "SessionStart"))
    }

    /// A present but malformed `conversationId` is refused, never a fallback to
    /// `session_id`.
    func testAMalformedConversationIdIsRefused() {
        for payload in [
            #"{"conversationId":null,"session_id":"ag-1"}"#,
            #"{"conversationId":123,"session_id":"ag-1"}"#,
            #"{"conversationId":"","session_id":"ag-1"}"#,
        ] {
            XCTAssertThrowsError(try wire(payload, declared: "SessionStart"), payload)
        }
    }
}
