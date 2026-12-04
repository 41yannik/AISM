import XCTest
import DomainCore
@testable import HookContract

final class HookContractTests: XCTestCase {

    let observedAt = Date(timeIntervalSince1970: 1_000_000)

    /// Realistic Claude Code hook payload including fields that must be dropped.
    func hookJSON(_ eventName: String, extra: [String: Any] = [:]) -> Data {
        var object: [String: Any] = [
            "session_id": "sess-123",
            "transcript_path": "/Users/dev/.claude/projects/x/sess-123.jsonl",
            "cwd": "/Users/dev/Developer/my-project",
            "hook_event_name": eventName,
        ]
        for (key, value) in extra { object[key] = value }
        return try! JSONSerialization.data(withJSONObject: object)
    }

    func makeWire(_ eventName: String, extra: [String: Any] = [:]) throws -> WireEvent {
        try HookEventMapper.wireEvent(
            hookJSON: hookJSON(eventName, extra: extra),
            eventID: "evt-1",
            observedAt: observedAt,
            tty: "/dev/ttys007",
            parentPID: 4711,
            processTree: [4711, 4700]
        )
    }

    // MARK: Relay side

    func testSessionStartMapsToWireEvent() throws {
        let wire = try makeWire("SessionStart")
        XCTAssertEqual(wire.schemaVersion, 2)
        XCTAssertEqual(wire.provider, "claude-code")
        XCTAssertEqual(wire.providerSessionID, "sess-123")
        XCTAssertEqual(wire.hookEventName, "SessionStart")
        XCTAssertEqual(wire.cwd, "/Users/dev/Developer/my-project")
        XCTAssertEqual(wire.tty, "/dev/ttys007")
        XCTAssertEqual(wire.parentPID, 4711)
        XCTAssertEqual(wire.processTree, [4711, 4700])
        XCTAssertNil(wire.notificationType)
    }

    func testUnknownHookEventThrows() {
        XCTAssertThrowsError(try makeWire("PreToolUse")) { error in
            XCTAssertEqual(error as? HookMappingError, .unknownHookEvent("PreToolUse"))
        }
    }

    func testProviderSpecificLifecycleNamesNormalizeWithoutContent() throws {
        let gemini = try HookEventMapper.wireEvent(
            hookJSON: hookJSON("BeforeAgent"),
            provider: "Google",
            eventID: "gemini-1",
            observedAt: observedAt,
            tty: nil,
            parentPID: nil,
            processTree: [])
        XCTAssertEqual(gemini.provider, "gemini-cli")
        XCTAssertEqual(gemini.hookEventName, "UserPromptSubmit")

        let mistral = try HookEventMapper.wireEvent(
            hookJSON: hookJSON("post_agent"),
            provider: "Mistral",
            eventID: "vibe-1",
            observedAt: observedAt,
            tty: nil,
            parentPID: nil,
            processTree: [])
        XCTAssertEqual(mistral.provider, "mistral-vibe")
        XCTAssertEqual(mistral.hookEventName, "Stop")
    }

    func testGrokNativeCamelCaseContractMapsToCanonicalWireEvent() throws {
        let payload = try JSONSerialization.data(withJSONObject: [
            "hookEventName": "UserPromptSubmit",
            "sessionId": "grok-session-1",
            "cwd": "/repo/Sources/Feature",
            "workspaceRoot": "/repo",
            "prompt": "GROK-SECRET-PROMPT",
            "transcriptPath": "/tmp/grok-secret.jsonl",
        ])
        let wire = try HookEventMapper.wireEvent(
            hookJSON: payload,
            provider: "grok",
            eventID: "grok-1",
            observedAt: observedAt,
            tty: nil,
            parentPID: nil,
            processTree: [])

        XCTAssertEqual(wire.provider, "grok")
        XCTAssertEqual(wire.providerSessionID, "grok-session-1")
        XCTAssertEqual(wire.hookEventName, "UserPromptSubmit")
        XCTAssertEqual(wire.cwd, "/repo/Sources/Feature")
        XCTAssertEqual(wire.workspaceRoot, "/repo")
        let encoded = String(decoding: try JSONEncoder().encode(wire), as: UTF8.self)
        XCTAssertFalse(encoded.contains("GROK-SECRET-PROMPT"))
        XCTAssertFalse(encoded.contains("grok-secret.jsonl"))
    }

    func testGrokConflictingNativeAndCompatibilityIdentityIsRejected() {
        let payload = try! JSONSerialization.data(withJSONObject: [
            "hook_event_name": "Stop",
            "hookEventName": "SessionEnd",
            "session_id": "same-session",
            "sessionId": "same-session",
        ])
        XCTAssertThrowsError(
            try HookEventMapper.wireEvent(
                hookJSON: payload,
                provider: "grok",
                eventID: "grok-conflict",
                observedAt: observedAt,
                tty: nil,
                parentPID: nil,
                processTree: []
            )
        ) { error in
            XCTAssertEqual(
                error as? HookMappingError,
                .invalidPayload("conflicting hook_event_name aliases"))
        }
    }

    /// The camelCase alias is accepted only for Grok and Antigravity. For other
    /// providers a lone camelCase event name is invalid input rather than a guess.
    func testCamelCaseEventAliasIsNotReadForOtherProviders() {
        for provider in ["claude-code", "cursor"] {
            let payload = try! JSONSerialization.data(withJSONObject: [
                "hookEventName": "Stop",
                "session_id": "same-session",
            ])
            XCTAssertThrowsError(
                try HookEventMapper.wireEvent(
                    hookJSON: payload,
                    provider: provider,
                    eventID: "camel-\(provider)",
                    observedAt: observedAt,
                    tty: nil,
                    parentPID: nil,
                    processTree: []
                ), provider
            ) { error in
                XCTAssertEqual(error as? HookMappingError, .invalidJSON)
            }
        }
    }

    /// Foreign Cursor or Grok fields arriving on a default `claude-code` hook
    /// payload fail closed instead of creating duplicate ghost rows.
    func testForeignCursorAndGrokPayloadMarkersAreRejectedForClaudeCode() {
        let payloads: [[String: Any]] = [
            ["hook_event_name": "SessionStart", "session_id": "s1", "conversation_id": "c1"],
            ["hook_event_name": "SessionStart", "session_id": "s1", "generation_id": "g1"],
            ["hook_event_name": "SessionStart", "session_id": "s1", "workspace_roots": ["/tmp/p"]],
            ["hook_event_name": "SessionStart", "session_id": "s1", "hookEventName": "SessionStart"],
            ["hook_event_name": "SessionStart", "session_id": "s1", "workspaceRoot": "/tmp/p"],
        ]
        for object in payloads {
            let data = try! JSONSerialization.data(withJSONObject: object)
            XCTAssertThrowsError(
                try HookEventMapper.wireEvent(
                    hookJSON: data,
                    provider: "claude-code",
                    eventID: "foreign-1",
                    observedAt: observedAt,
                    tty: nil,
                    parentPID: nil,
                    processTree: []
                ), "\(object)"
            ) { error in
                XCTAssertEqual(error as? HookMappingError, .invalidPayload("foreign provider payload"))
            }
        }
    }

    /// P2.8: session IDs and parent session IDs with path traversal tokens are
    /// rejected at both the relay boundary and the receiver boundary.
    func testUnsafePathTraversalSessionIDsAreRejected() {
        for bad in [".", "..", "../etc", "a/b", "a\\b", "foo..bar"] {
            let payload = try! JSONSerialization.data(withJSONObject: [
                "hook_event_name": "SessionStart",
                "session_id": bad,
            ])
            XCTAssertThrowsError(
                try HookEventMapper.wireEvent(
                    hookJSON: payload, provider: "claude-code", eventID: "e1",
                    observedAt: observedAt, tty: nil, parentPID: nil, processTree: []),
                "relay session_id \(bad)")

            let parentPayload = try! JSONSerialization.data(withJSONObject: [
                "hook_event_name": "SessionStart",
                "session_id": "valid-session",
                "parent_session_id": bad,
            ])
            XCTAssertThrowsError(
                try HookEventMapper.wireEvent(
                    hookJSON: parentPayload, provider: "claude-code", eventID: "e2",
                    observedAt: observedAt, tty: nil, parentPID: nil, processTree: []),
                "relay parent_session_id \(bad)")

            let badWire = WireEvent(
                schemaVersion: HookEventMapper.wireSchemaVersion,
                eventID: "e3",
                provider: "claude-code",
                providerSessionID: bad,
                hookEventName: "SessionStart",
                notificationType: nil,
                cwd: nil,
                workspaceRoot: nil,
                tty: nil,
                parentPID: nil,
                processTree: [],
                observedAtMicros: 1_000_000)
            XCTAssertThrowsError(
                try HookEventMapper.sessionEvent(from: badWire, receivedAt: observedAt),
                "receiver session_id \(bad)")

            let badParentWire = WireEvent(
                schemaVersion: HookEventMapper.wireSchemaVersion,
                eventID: "e4",
                provider: "claude-code",
                providerSessionID: "valid-session",
                hookEventName: "SessionStart",
                notificationType: nil,
                cwd: nil,
                workspaceRoot: nil,
                tty: nil,
                parentPID: nil,
                processTree: [],
                observedAtMicros: 1_000_000,
                parentSessionID: bad)
            XCTAssertThrowsError(
                try HookEventMapper.sessionEvent(from: badParentWire, receivedAt: observedAt),
                "receiver parent_session_id \(bad)")
        }
    }

    func testEveryDeclaredProviderCanProduceAValidatedStatusEvent() throws {
        for descriptor in AIProviderCatalog.all {
            let wire = try HookEventMapper.wireEvent(
                hookJSON: hookJSON("Stop"),
                provider: descriptor.id,
                eventID: "event-\(descriptor.id)",
                observedAt: observedAt,
                tty: nil,
                parentPID: nil,
                processTree: [])
            let event = try HookEventMapper.sessionEvent(
                from: wire,
                receivedAt: observedAt.addingTimeInterval(0.1))
            XCTAssertEqual(event.observation.key.provider, descriptor.id)
            XCTAssertEqual(event.kind, .stop(windowFocused: false))
        }
    }

    func testEveryDeclaredProviderCanCloseAParentedOrStandaloneSession() throws {
        for descriptor in AIProviderCatalog.all {
            let wire = try HookEventMapper.wireEvent(
                hookJSON: hookJSON(
                    "SessionEnd",
                    extra: [
                        "parent_session_id": "parent-\(descriptor.id)"
                    ]),
                provider: descriptor.id,
                eventID: "end-\(descriptor.id)",
                observedAt: observedAt,
                tty: nil,
                parentPID: nil,
                processTree: [])
            let event = try HookEventMapper.sessionEvent(
                from: wire,
                receivedAt: observedAt.addingTimeInterval(0.1))
            XCTAssertEqual(event.observation.key.provider, descriptor.id)
            XCTAssertEqual(event.observation.parentSessionID, "parent-\(descriptor.id)")
            XCTAssertEqual(event.kind, .sessionEnd)

            let state = Reducer.reduce(.empty, event)
            let record = try XCTUnwrap(state.sessions[event.observation.key.storageKey])
            let session = SessionProjector.project(record, now: observedAt.addingTimeInterval(1))
            XCTAssertEqual(session.lifecycle, .closed)
            XCTAssertFalse(SessionSort.shouldPresent(session, now: observedAt.addingTimeInterval(1)))
        }
    }

    func testWorkspaceRootIsCarriedSeparatelyFromNestedCWD() throws {
        let wire = try HookEventMapper.wireEvent(
            hookJSON: hookJSON(
                "CwdChanged",
                extra: [
                    "cwd": "/repo/Sources/Feature",
                    "workspace_root": "/repo",
                ]),
            eventID: "workspace-1",
            observedAt: observedAt,
            tty: nil,
            parentPID: nil,
            processTree: [])
        let event = try HookEventMapper.sessionEvent(
            from: wire,
            receivedAt: observedAt.addingTimeInterval(0.1))
        XCTAssertEqual(event.observation.cwd, "/repo/Sources/Feature")
        XCTAssertEqual(event.observation.workspaceRoot, "/repo")
    }

    func testParentIDCrossesTheAllowlistWithoutPromptContent() throws {
        let wire = try makeWire(
            "UserPromptSubmit",
            extra: [
                "parent_session_id": "root-1",
                "prompt": "SECRET-PROMPT-CONTENT",
            ])
        let event = try HookEventMapper.sessionEvent(
            from: wire, receivedAt: observedAt.addingTimeInterval(0.1))

        XCTAssertEqual(wire.parentSessionID, "root-1")
        XCTAssertEqual(event.observation.parentSessionID, "root-1")
        let encoded = String(decoding: try JSONEncoder().encode(wire), as: UTF8.self)
        XCTAssertFalse(encoded.contains("SECRET-PROMPT-CONTENT"))
    }

    func testConflictingParentAliasesAreRejected() {
        XCTAssertThrowsError(
            try makeWire(
                "Stop",
                extra: [
                    "parent_session_id": "root-a",
                    "parentSessionId": "root-b",
                ])
        ) { error in
            XCTAssertEqual(
                error as? HookMappingError,
                .invalidPayload("conflicting parent session aliases"))
        }
    }

    func testMissingSessionIDThrows() {
        let data = try! JSONSerialization.data(withJSONObject: ["hook_event_name": "Stop"])
        XCTAssertThrowsError(
            try HookEventMapper.wireEvent(
                hookJSON: data, eventID: "evt-1", observedAt: observedAt,
                tty: nil, parentPID: nil, processTree: []
            )
        ) { error in
            XCTAssertEqual(error as? HookMappingError, .missingSessionID)
        }
    }

    func testInvalidJSONThrows() {
        XCTAssertThrowsError(
            try HookEventMapper.wireEvent(
                hookJSON: Data("garbage".utf8), eventID: "evt-1", observedAt: observedAt,
                tty: nil, parentPID: nil, processTree: []
            )
        ) { error in
            XCTAssertEqual(error as? HookMappingError, .invalidJSON)
        }
    }

    func testExplicitNotificationTypeIsUsed() throws {
        let wire = try makeWire(
            "Notification",
            extra: [
                "notification_type": "elicitation_dialog",
                "message": "Some dialog text",
            ])
        XCTAssertEqual(wire.notificationType, "elicitation_dialog")
    }

    /// Claude Code's real hooks contract sends an explicit `notification_type`
    /// on every Notification payload (only `title` is optional), so a message
    /// without one is malformed/legacy input, not a real message the guess
    /// was needed for. Guessing from a bare "permission" substring also
    /// misfires on resolved grants, denials, and unrelated config notices
    /// (verified live against a real running instance), so claude-code no
    /// longer guesses: it reports `unclassified` and lets the real,
    /// unconditional `PermissionRequest` hook carry the exact case instead.
    func testAmbiguousPermissionMentionIsUnclassifiedForClaudeCode() throws {
        let wire = try makeWire(
            "Notification",
            extra: [
                "message": "Claude needs your permission to use Bash"
            ])
        XCTAssertEqual(wire.notificationType, "unclassified")
    }

    func testWaitingMessageIsUnclassifiedForClaudeCode() throws {
        let wire = try makeWire(
            "Notification",
            extra: [
                "message": "Claude is waiting for your input"
            ])
        XCTAssertEqual(wire.notificationType, "unclassified")
    }

    func testUnknownMessageIsUnclassified() throws {
        let wire = try makeWire("Notification", extra: ["message": "Something new"])
        XCTAssertEqual(wire.notificationType, "unclassified")
    }

    /// Every OTHER provider keeps the text-derived guess: nothing in this
    /// codebase verifies whether Codex/Gemini/Kimi ever send an explicit
    /// notification_type, so removing the guess there would silently and
    /// permanently stop detecting their permission prompts — a worse failure
    /// than the rare false positive the guess can cause.
    func testNonClaudeCodeProviderStillGuessesFromMessageText() throws {
        let wire = try HookEventMapper.wireEvent(
            hookJSON: hookJSON(
                "Notification",
                extra: [
                    "message": "Claude needs your permission to use Bash"
                ]),
            provider: "codex", eventID: "evt-1", observedAt: observedAt,
            tty: nil, parentPID: nil, processTree: [])
        XCTAssertEqual(wire.notificationType, "permission_prompt")
    }

    /// Codex' `Interrupt` payload (schema `interrupt.command.input`): the
    /// required fields include `model`, `permission_mode`, `transcript_path`
    /// and `turn_id`; only the lifecycle edge may cross the relay.
    func testCodexInterruptMapsToTurnInterrupted() throws {
        let wire = try HookEventMapper.wireEvent(
            hookJSON: hookJSON(
                "Interrupt",
                extra: [
                    "model": "gpt-6-astra", "permission_mode": "default",
                    "transcript_path": "/private/rollout.jsonl", "turn_id": "turn-1",
                ]),
            provider: "codex", eventID: "evt-1", observedAt: observedAt,
            tty: nil, parentPID: nil, processTree: [])
        XCTAssertEqual(wire.hookEventName, "Interrupt")
        XCTAssertNil(wire.modelID, "codex has no verified model producer contract")
        let encoded = String(decoding: try JSONEncoder().encode(wire), as: UTF8.self)
        XCTAssertFalse(encoded.contains("rollout.jsonl"))
        XCTAssertEqual(
            try HookEventMapper.sessionEvent(from: wire, receivedAt: observedAt).kind,
            .turnInterrupted)
    }

    func testWireEventNeverContainsPromptOrMessageContent() throws {
        let wire = try makeWire(
            "UserPromptSubmit",
            extra: [
                "prompt": "SECRET-PROMPT-CONTENT",
                "message": "SECRET-MESSAGE",
            ])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = String(decoding: try encoder.encode(wire), as: UTF8.self)
        XCTAssertFalse(encoded.contains("SECRET-PROMPT-CONTENT"))
        XCTAssertFalse(encoded.contains("SECRET-MESSAGE"))
        XCTAssertFalse(encoded.contains("transcript_path"))
        XCTAssertFalse(encoded.contains(".jsonl"))
    }

    /// tool_name (a fixed, small vocabulary) is allowlisted; tool_input (the
    /// command, file contents, arguments) never is, on any of the three hook
    /// events that carry both.
    func testWireEventNeverContainsToolInput() throws {
        for eventName in ["PermissionRequest", "PostToolUse", "PostToolUseFailure"] {
            let wire = try makeWire(
                eventName,
                extra: [
                    "tool_name": "Bash",
                    "tool_input": ["command": "SECRET-COMMAND-TEXT"],
                ])
            XCTAssertEqual(wire.toolName, "Bash", eventName)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let encoded = String(decoding: try encoder.encode(wire), as: UTF8.self)
            XCTAssertFalse(encoded.contains("SECRET-COMMAND-TEXT"), eventName)
        }
    }

    func testNotificationWireEventForwardsClassificationNotMessageText() throws {
        // The classifier is the only code path that reads message text; prove
        // it forwards the classification token but never the raw message,
        // for a provider that still exercises the text-derived branch.
        let wire = try HookEventMapper.wireEvent(
            hookJSON: hookJSON(
                "Notification",
                extra: [
                    "message": "SECRET-NOTIFICATION-BODY: Claude needs your permission to use Bash"
                ]),
            provider: "codex", eventID: "evt-1", observedAt: observedAt,
            tty: nil, parentPID: nil, processTree: [])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = String(decoding: try encoder.encode(wire), as: UTF8.self)
        XCTAssertFalse(encoded.contains("SECRET-NOTIFICATION-BODY"))
        XCTAssertEqual(wire.notificationType, "permission_prompt")
    }

    // MARK: Receiver side

    func receivedEvent(
        _ eventName: String, notificationType: String? = nil, toolName: String? = nil
    ) throws -> SessionEvent {
        let wire = WireEvent(
            schemaVersion: 2, eventID: "evt-9", provider: "claude-code",
            providerSessionID: "sess-123", hookEventName: eventName,
            notificationType: notificationType, cwd: "/tmp/proj",
            tty: nil, parentPID: nil, processTree: [],
            observedAtMicros: Int64(observedAt.timeIntervalSince1970 * 1_000_000),
            eventSource: nil, toolName: toolName
        )
        return try HookEventMapper.sessionEvent(from: wire, receivedAt: observedAt.addingTimeInterval(0.2))
    }

    func validReceiverWire() -> WireEvent {
        WireEvent(
            schemaVersion: 2, eventID: "evt-9", provider: "claude-code",
            providerSessionID: "sess-123", hookEventName: "Stop",
            notificationType: nil, cwd: "/tmp/proj", tty: "/dev/ttys007",
            parentPID: 4711, processTree: [4711, 4700],
            observedAtMicros: Int64(observedAt.timeIntervalSince1970 * 1_000_000),
            parentStartTimeMicros: 999
        )
    }

    func testReceiverMapsHookNamesToKinds() throws {
        XCTAssertEqual(try receivedEvent("SessionStart").kind, .sessionStart)
        XCTAssertEqual(try receivedEvent("UserPromptSubmit").kind, .userPromptSubmit)
        XCTAssertEqual(try receivedEvent("Stop").kind, .stop(windowFocused: false))
        XCTAssertEqual(try receivedEvent("SessionEnd").kind, .sessionEnd)
        XCTAssertEqual(
            try receivedEvent("Notification", notificationType: "permission_prompt").kind,
            .notification(.permissionPrompt)
        )
    }

    func testNewHookEventsMapToKinds() throws {
        XCTAssertEqual(try receivedEvent("PermissionRequest").kind, .notification(.permissionPrompt))
        XCTAssertEqual(try receivedEvent("PermissionResult").kind, .permissionResolved)
        XCTAssertEqual(try receivedEvent("InputResult").kind, .inputResolved)
        XCTAssertEqual(try receivedEvent("StopFailure").kind, .stopFailure)
        XCTAssertEqual(try receivedEvent("CwdChanged").kind, .metadataOnly)
    }

    /// Claude Code fires no dedicated event when a permission prompt is
    /// answered; a completed tool call (success or failure) is what the
    /// reducer treats as the closest available resolution signal.
    func testPostToolUseAndPostToolUseFailureMapToToolCompleted() throws {
        XCTAssertEqual(try receivedEvent("PostToolUse").kind, .toolCompleted)
        XCTAssertEqual(try receivedEvent("PostToolUseFailure").kind, .toolCompleted)
    }

    func testReceiverThreadsToolNameIntoTheSessionEvent() throws {
        XCTAssertEqual(try receivedEvent("PostToolUse", toolName: "Bash").toolName, "Bash")
    }

    /// tool_name crosses the relay for exactly the three hook events that
    /// need it to correlate a permission prompt with its resolution.
    /// tool_input (the command, file contents, ...) is never read at all —
    /// see testWireEventNeverContainsPromptOrMessageContent for that half.
    func testToolNameIsExtractedOnlyForToolNameBearingHookEvents() throws {
        XCTAssertEqual(try makeWire("PermissionRequest", extra: ["tool_name": "Bash"]).toolName, "Bash")
        XCTAssertEqual(try makeWire("PostToolUse", extra: ["tool_name": "Write"]).toolName, "Write")
        XCTAssertEqual(
            try makeWire("PostToolUseFailure", extra: ["tool_name": "Bash"]).toolName, "Bash")
        // A stray tool_name on an event that doesn't carry one is ignored,
        // not forwarded.
        XCTAssertNil(try makeWire("Stop", extra: ["tool_name": "Bash"]).toolName)
    }

    func testReceiverMapsUnclassifiedNotificationToMetadataOnly() throws {
        XCTAssertEqual(
            try receivedEvent("Notification", notificationType: "unclassified").kind,
            .metadataOnly
        )
        XCTAssertEqual(try receivedEvent("Notification", notificationType: nil).kind, .metadataOnly)
    }

    func testReceiverRejectsUnsupportedSchemaVersion() {
        let wire = WireEvent(
            schemaVersion: 3, eventID: "evt-9", provider: "claude-code",
            providerSessionID: "sess-123", hookEventName: "Stop",
            notificationType: nil, cwd: nil, tty: nil, parentPID: nil,
            processTree: [], observedAtMicros: Int64(observedAt.timeIntervalSince1970 * 1_000_000)
        )
        XCTAssertThrowsError(try HookEventMapper.sessionEvent(from: wire, receivedAt: observedAt)) { error in
            XCTAssertEqual(error as? HookMappingError, .unsupportedSchemaVersion(3))
        }
    }

    func testWireEventCarriesMicrosecondsNotSecondPrecision() throws {
        let t = Date(timeIntervalSince1970: 1_000_000.123456)
        let wire = try HookEventMapper.wireEvent(
            hookJSON: hookJSON("Stop"), eventID: "e", observedAt: t,
            tty: nil, parentPID: nil, processTree: [])
        XCTAssertEqual(wire.schemaVersion, 2)
        XCTAssertEqual(wire.observedAtMicros, 1_000_000_123_456)
    }

    func testReceiverRebuildsSubSecondObservedAt() throws {
        let wire = WireEvent(
            schemaVersion: 2, eventID: "e", provider: "claude-code",
            providerSessionID: "s", hookEventName: "Stop", notificationType: nil,
            cwd: "/tmp/p", tty: nil, parentPID: nil, processTree: [],
            observedAtMicros: 1_000_000_800_000)
        let event = try HookEventMapper.sessionEvent(from: wire, receivedAt: Date())
        XCTAssertEqual(event.observedAt.timeIntervalSince1970, 1_000_000.8, accuracy: 0.0005)
    }

    func testReceiverRejectsSchemaVersion1() {
        let wire = WireEvent(
            schemaVersion: 1, eventID: "e", provider: "claude-code",
            providerSessionID: "s", hookEventName: "Stop", notificationType: nil,
            cwd: nil, tty: nil, parentPID: nil, processTree: [], observedAtMicros: 0)
        XCTAssertThrowsError(try HookEventMapper.sessionEvent(from: wire, receivedAt: Date())) {
            XCTAssertEqual($0 as? HookMappingError, .unsupportedSchemaVersion(1))
        }
    }

    func testReceiverRejectsOversizedSessionID() {
        let wire = WireEvent(
            schemaVersion: 2, eventID: "e", provider: "claude-code",
            providerSessionID: String(repeating: "x", count: 5_000), hookEventName: "Stop",
            notificationType: nil, cwd: nil, tty: nil, parentPID: nil, processTree: [],
            observedAtMicros: 1)
        XCTAssertThrowsError(try HookEventMapper.sessionEvent(from: wire, receivedAt: Date())) {
            XCTAssertEqual($0 as? HookMappingError, .invalidPayload("session id too long"))
        }
    }

    func testReceiverRejectsInvalidIdentityAndBoundedFields() {
        typealias Mutation = (inout WireEvent) -> Void
        let cases: [(String, String, Mutation)] = [
            ("provider", "unsupported provider", { $0.provider = "other" }),
            ("empty event id", "event id is empty", { $0.eventID = "  " }),
            (
                "long event id", "event id too long",
                {
                    $0.eventID = String(repeating: "e", count: HookEventMapper.maxEventIDBytes + 1)
                }
            ),
            ("empty session id", "session id is empty", { $0.providerSessionID = "\n" }),
            (
                "long tty", "tty too long",
                {
                    $0.tty = String(repeating: "t", count: HookEventMapper.maxTTYBytes + 1)
                }
            ),
            (
                "long notification", "notification type too long",
                {
                    $0.notificationType = String(
                        repeating: "n", count: HookEventMapper.maxNotificationTypeBytes + 1)
                }
            ),
            (
                "long tool name", "tool name too long",
                {
                    $0.toolName = String(repeating: "t", count: HookEventMapper.maxToolNameBytes + 1)
                }
            ),
            (
                "self parent", "invalid parent session id",
                {
                    $0.parentSessionID = $0.providerSessionID
                }
            ),
            (
                "parent with control character", "invalid parent session id",
                {
                    $0.parentSessionID = "root\u{0007}"
                }
            ),
            (
                "long parent", "invalid parent session id",
                {
                    $0.parentSessionID = String(
                        repeating: "p", count: HookEventMapper.maxSessionIDBytes + 1)
                }
            ),
            (
                "tool name with control character", "tool name contains control characters",
                {
                    $0.toolName = "Bash\u{0007}"
                }
            ),
            ("zero parent pid", "parent pid must be positive", { $0.parentPID = 0 }),
            (
                "negative process pid", "process tree pid must be positive",
                {
                    $0.processTree = [4711, -1]
                }
            ),
            (
                "zero start time", "parent start time must be positive",
                {
                    $0.parentStartTimeMicros = 0
                }
            ),
            (
                "start time without pid", "parent start time requires parent pid",
                {
                    $0.parentPID = nil
                }
            ),
            (
                "zero observed time", "observed time must be positive",
                {
                    $0.observedAtMicros = 0
                }
            ),
        ]

        for (name, reason, mutate) in cases {
            var wire = validReceiverWire()
            mutate(&wire)
            XCTAssertThrowsError(
                try HookEventMapper.sessionEvent(from: wire, receivedAt: observedAt),
                name
            ) { error in
                XCTAssertEqual(error as? HookMappingError, .invalidPayload(reason), name)
            }
        }
    }

    func testReceiverRejectsObservedTimeBeyondFutureSkew() {
        var wire = validReceiverWire()
        wire.observedAtMicros = Int64(
            (observedAt.addingTimeInterval(HookEventMapper.maxFutureSkew + 1)
                .timeIntervalSince1970 * 1_000_000).rounded()
        )
        XCTAssertThrowsError(
            try HookEventMapper.sessionEvent(from: wire, receivedAt: observedAt)
        ) { error in
            XCTAssertEqual(
                error as? HookMappingError,
                .invalidPayload("observed time too far in future")
            )
        }
    }

    func testReceiverAcceptsObservedTimeAtFutureSkewBoundary() throws {
        var wire = validReceiverWire()
        wire.observedAtMicros = Int64(
            (observedAt.addingTimeInterval(HookEventMapper.maxFutureSkew)
                .timeIntervalSince1970 * 1_000_000).rounded()
        )
        XCTAssertNoThrow(try HookEventMapper.sessionEvent(from: wire, receivedAt: observedAt))
    }

    /// A stamp inside the tolerance is accepted, but must not travel into the
    /// ledger as-is: a future-dated witness would stay "fresh" for its whole
    /// TTL while every honest one aged past it.
    func testReceiverClampsAFutureObservedTimeToReceipt() throws {
        var wire = validReceiverWire()
        wire.observedAtMicros = Int64(
            (observedAt.addingTimeInterval(120)
                .timeIntervalSince1970 * 1_000_000).rounded()
        )

        let event = try HookEventMapper.sessionEvent(from: wire, receivedAt: observedAt)

        XCTAssertEqual(event.observedAt, observedAt)
        XCTAssertLessThanOrEqual(event.observedAt, event.receivedAt)
    }

    func testReceiverKeepsAPastObservedTimeUntouched() throws {
        var wire = validReceiverWire()
        let earlier = observedAt.addingTimeInterval(-45)
        wire.observedAtMicros = Int64(
            (earlier.timeIntervalSince1970 * 1_000_000).rounded())

        let event = try HookEventMapper.sessionEvent(from: wire, receivedAt: observedAt)

        XCTAssertEqual(
            event.observedAt.timeIntervalSince1970, earlier.timeIntervalSince1970,
            accuracy: 0.000_01)
    }

    func testReceiverCapsProcessTreeDepth() throws {
        let wire = WireEvent(
            schemaVersion: 2, eventID: "e", provider: "claude-code",
            providerSessionID: "s", hookEventName: "Stop", notificationType: nil,
            cwd: nil, tty: nil, parentPID: nil, processTree: Array(repeating: 1, count: 500),
            observedAtMicros: 1)
        let event = try HookEventMapper.sessionEvent(from: wire, receivedAt: Date())
        XCTAssertLessThanOrEqual(event.observation.processTree.count, 64)
    }

    func testReceiverProducesHookSourceAndObservation() throws {
        let event = try receivedEvent("UserPromptSubmit")
        XCTAssertEqual(event.source, .hook)
        XCTAssertEqual(
            event.observation.key,
            SessionKey(provider: "claude-code", providerSessionID: "sess-123"))
        XCTAssertEqual(event.observation.cwd, "/tmp/proj")
        XCTAssertEqual(event.observedAt, observedAt)
    }

    func testParentStartTimeReachesObservation() throws {
        let wire = WireEvent(
            schemaVersion: 2, eventID: "e1", provider: "claude-code",
            providerSessionID: "s1", hookEventName: "SessionStart",
            notificationType: nil, cwd: "/tmp/p", tty: nil, parentPID: 42,
            processTree: [42], observedAtMicros: 1_000_000,
            parentStartTimeMicros: 777)
        let event = try XCTUnwrap(HookEventMapper.sessionEvent(from: wire, receivedAt: Date()))
        XCTAssertEqual(event.observation.parentPID, 42)
        XCTAssertEqual(event.observation.processStartTimeMicros, 777)
    }

    func testMissingParentStartTimeStaysNil() throws {
        // Old relays omit the field; decoding must tolerate its absence.
        let json =
            #"{"schemaVersion":2,"eventID":"e2","provider":"claude-code","providerSessionID":"s1","hookEventName":"Stop","processTree":[],"observedAtMicros":1000000}"#
        let wire = try JSONDecoder().decode(WireEvent.self, from: Data(json.utf8))
        XCTAssertNil(wire.parentStartTimeMicros)
    }
}

/// An identity that reaches a storage key, the state file and a panel label has
/// to survive all three. A control character does not: measured against a
/// running server, a session id carrying NUL and BEL was accepted and stored as
/// `claude-code#ctrl\u{0}\u{7}x`.
final class WireIdentityValidationTests: XCTestCase {

    private let observedAt = Date(timeIntervalSince1970: 1_700_000_000)

    private func wire(
        sessionID: String = "sess-1", eventID: String = "evt-1",
        cwd: String? = "/tmp/proj", tty: String? = nil,
        notificationType: String? = nil
    ) -> WireEvent {
        WireEvent(
            schemaVersion: 2, eventID: eventID, provider: "claude-code",
            providerSessionID: sessionID, hookEventName: "SessionStart",
            notificationType: notificationType, cwd: cwd, tty: tty,
            parentPID: 4711, processTree: [4711],
            observedAtMicros: Int64(observedAt.timeIntervalSince1970 * 1_000_000),
            parentStartTimeMicros: 999)
    }

    private func map(_ event: WireEvent) throws -> SessionEvent {
        try HookEventMapper.sessionEvent(from: event, receivedAt: observedAt)
    }

    func testASessionIDWithControlCharactersIsRejected() {
        for scalar in ["\u{0}", "\u{7}", "\u{1B}", "\n", "\r"] {
            XCTAssertThrowsError(
                try map(wire(sessionID: "sess\(scalar)1")),
                "control character \(scalar.debugDescription) passed")
        }
    }

    func testAnEventIDWithControlCharactersIsRejected() {
        XCTAssertThrowsError(try map(wire(eventID: "evt\u{0}1")))
    }

    /// Paths are laxer on purpose: a newline in a directory name is legal on
    /// macOS, so rejecting it would reject a real workspace.
    func testAPathWithANewlineIsAcceptedButANullByteIsNot() throws {
        XCTAssertNoThrow(try map(wire(cwd: "/tmp/od\nd name")))
        XCTAssertThrowsError(try map(wire(cwd: "/tmp/nul\u{0}here")))
    }

    /// Audit lead 3: a path that is not absolute could reach an editor
    /// launcher as an option. The receiver keeps the event and drops only the
    /// path, so the reducer keeps the session's last good one.
    func testANonAbsolutePathArrivesAsNil() throws {
        for path in ["relative/x", "-rf", "--foo", "~/project", ""] {
            var event = wire(cwd: path)
            event.workspaceRoot = path
            let mapped = try map(event)
            XCTAssertNil(mapped.observation.cwd, "cwd \(path.debugDescription) kept")
            XCTAssertNil(
                mapped.observation.workspaceRoot, "workspace root \(path.debugDescription) kept")
        }
        var event = wire(cwd: "/tmp/proj")
        event.workspaceRoot = "/tmp/proj"
        let mapped = try map(event)
        XCTAssertEqual(mapped.observation.cwd, "/tmp/proj", "an absolute path stays")
        XCTAssertEqual(mapped.observation.workspaceRoot, "/tmp/proj")
    }

    func testTTYAndNotificationTypeAreCheckedToo() {
        XCTAssertThrowsError(try map(wire(tty: "/dev/tty\u{0}s1")))
        XCTAssertThrowsError(try map(wire(notificationType: "perm\u{0}ission")))
    }

    /// The ordinary case must stay ordinary.
    func testACleanIdentityStillMaps() throws {
        XCTAssertNoThrow(try map(wire()))
    }
}
