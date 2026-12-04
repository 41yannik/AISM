import XCTest
import DomainCore
@testable import HookContract

/// The structured model field is the ONLY model input, and it is bounded.
final class ModelIdentityWireTests: XCTestCase {

    private func wire(
        _ payload: [String: Any], provider: String = "qwen-code",
        hookName: String = "SessionStart"
    ) throws -> WireEvent {
        var object = payload
        object["hook_event_name"] = hookName
        object["session_id"] = "synthetic-session"
        return try HookEventMapper.wireEvent(
            hookJSON: try JSONSerialization.data(withJSONObject: object),
            provider: provider, eventID: "evt-1",
            observedAt: Date(timeIntervalSince1970: 1_000),
            tty: nil, parentPID: nil, processTree: [])
    }

    func testQwenSessionStartModelCrossesAsStructuredIdentity() throws {
        let event = try wire(["model": "qwen3-coder-plus"])
        XCTAssertEqual(event.modelVendor, "alibaba")
        XCTAssertEqual(event.modelID, "qwen3-coder-plus")
        let session = try HookEventMapper.sessionEvent(
            from: event, receivedAt: Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(session.observation.key.provider, "qwen-code")
        XCTAssertEqual(
            session.observation.modelIdentity,
            ModelIdentity(vendorID: "alibaba", modelID: "qwen3-coder-plus"))
    }

    func testUnsupportedProviderCannotInjectModelFields() throws {
        let event = try wire(["model": "deepseek-v3.2"], provider: "gemini-cli")
        XCTAssertNil(event.modelVendor)
        XCTAssertNil(event.modelID)

        var crafted = event
        crafted.modelVendor = "deepseek"
        crafted.modelID = "deepseek-v3.2"
        XCTAssertEqual(HookEventMapper.modelIdentity(from: crafted), .absent)
        let session = try HookEventMapper.sessionEvent(
            from: crafted, receivedAt: Date(timeIntervalSince1970: 1_000))
        XCTAssertNil(session.observation.modelIdentity)
    }

    func testClaudeCodexCursorAndMiMoCarryModelOnLifecycleEvents() throws {
        let cases: [(provider: String, model: String, vendor: String)] = [
            ("claude-code", "claude-sonnet-4-5", "anthropic"),
            ("codex", "gpt-5.4", "openai"),
            ("cursor", "claude-opus-4-1", "anthropic"),
            ("mimo-code", "mimo-v2.5-pro", "xiaomi"),
        ]
        for entry in cases {
            for hook in ["SessionStart", "UserPromptSubmit", "Stop"] {
                let event = try wire(["model": entry.model], provider: entry.provider, hookName: hook)
                XCTAssertEqual(event.modelVendor, entry.vendor, "\(entry.provider)/\(hook)")
                XCTAssertEqual(event.modelID, entry.model, "\(entry.provider)/\(hook)")
            }
            let end = try wire(["model": entry.model], provider: entry.provider, hookName: "SessionEnd")
            XCTAssertNil(end.modelID, "\(entry.provider)/SessionEnd")
        }
    }

    func testModelBearingEventsFollowTheProviderContract() throws {
        // Qwen: model only on SessionStart.
        let qwenLate = try wire(["model": "glm-4.6"], hookName: "UserPromptSubmit")
        XCTAssertNil(qwenLate.modelVendor)
        XCTAssertNil(qwenLate.modelID)

        // OpenCode: the model is attached after creation and can race the
        // first working transition (measured on the reference machine
        // 2026-08-27), so the working and finishing events carry it.
        // SessionEnd never does.
        let opencodeWorking = try wire(
            ["model": "glm-4.6"], provider: "opencode",
            hookName: "UserPromptSubmit")
        XCTAssertEqual(opencodeWorking.modelVendor, "zhipu")
        XCTAssertEqual(opencodeWorking.modelID, "glm-4.6")

        let opencodeStop = try wire(
            ["model": "glm-4.6"], provider: "opencode",
            hookName: "Stop")
        XCTAssertEqual(opencodeStop.modelVendor, "zhipu")
        XCTAssertEqual(opencodeStop.modelID, "glm-4.6")

        let opencodeEnd = try wire(
            ["model": "glm-4.6"], provider: "opencode",
            hookName: "SessionEnd")
        XCTAssertNil(opencodeEnd.modelVendor)
        XCTAssertNil(opencodeEnd.modelID)
    }

    /// The OpenCode producer reports the client-side model token on
    /// SessionStart. The vendor comes from the model-id prefix, never from
    /// the provider id: OpenCode is the client, not the vendor.
    func testOpenCodeSessionStartModelsNormalizeToTheirVendors() throws {
        let cases = [
            ("glm-5.3-flash", "zhipu"),
            ("deepseek-v4-pro", "deepseek"),
            ("qwen3.8-max", "alibaba"),
            ("grok-4.5", "xai"),
        ]
        for (model, vendor) in cases {
            let event = try wire(["model": model], provider: "opencode")
            XCTAssertEqual(event.modelVendor, vendor, model)
            XCTAssertEqual(event.modelID, model, model)
            let session = try HookEventMapper.sessionEvent(
                from: event, receivedAt: Date(timeIntervalSince1970: 1_000))
            XCTAssertEqual(
                session.observation.modelIdentity,
                ModelIdentity(vendorID: vendor, modelID: model), model)
        }
    }

    /// A crafted wire event claiming OpenCode with vendor/model disagreement
    /// is rejected, not guessed into agreement.
    func testOpenCodeVendorConflictIsRejectedNotGuessed() throws {
        var event = try wire(["model": "glm-5.3-flash"], provider: "opencode")
        event.modelVendor = "deepseek"
        XCTAssertEqual(
            HookEventMapper.modelIdentity(from: event),
            .rejected(.vendorConflict))
    }

    func testInvalidModelFieldsAreDroppedWithoutCostingTheLifecycleEvent() throws {
        let oversized = String(repeating: "z", count: 200)
        for payload in [
            ["model": oversized],
            ["model": "glm-4.6\u{0007}"],
            ["model": "unknown-shape-9"],
        ] {
            let event = try wire(payload)
            XCTAssertNil(event.modelID, "\(payload)")
            XCTAssertNil(event.modelVendor, "\(payload)")
            // The event itself still arrives: a model label is metadata.
            let session = try HookEventMapper.sessionEvent(
                from: event, receivedAt: Date(timeIntervalSince1970: 1_000))
            XCTAssertEqual(session.kind, .sessionStart)
            XCTAssertNil(session.observation.modelIdentity)
        }
    }

    func testAReceivedWireEventWithABrokenModelFieldRejectsTheIdentityOnly() throws {
        var event = try wire(["model": "glm-4.6"])
        event.modelID = "glm 4.6 (fast)"
        XCTAssertEqual(
            HookEventMapper.modelIdentity(from: event),
            .rejected(.unsupportedCharacters))
        let session = try HookEventMapper.sessionEvent(
            from: event, receivedAt: Date(timeIntervalSince1970: 1_000))
        XCTAssertNil(session.observation.modelIdentity)
    }

    func testLegacyWireWithoutModelKeysStillDecodes() throws {
        let original = try wire([:])
        let encoded = try JSONEncoder().encode(original)
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "modelVendor")
        object.removeValue(forKey: "modelID")

        let decoded = try JSONDecoder().decode(
            WireEvent.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.modelVendor)
        XCTAssertNil(decoded.modelID)
        XCTAssertEqual(decoded.schemaVersion, HookEventMapper.wireSchemaVersion)
    }

    /// Every field the wire contract may ever carry. Anything outside this set
    /// is a schema leak, not a feature.
    private static let allowedWireKeys: Set<String> = [
        "schemaVersion", "eventID", "provider", "providerSessionID", "hookEventName",
        "notificationType", "cwd", "workspaceRoot", "tty", "parentPID", "processTree",
        "observedAtMicros", "parentStartTimeMicros", "parentSessionID", "hostProgram",
        "hostWindowToken", "eventSource", "toolName", "modelVendor", "modelID",
    ]

    /// Unknown-field privacy for every locally requested client: a payload
    /// stuffed with prompt, answer, tool argument, notification, cookie,
    /// credential and plain unknown fields must cross as the allowlist only.
    func testNoContentOrUnknownFieldSurvivesTheBoundaryForAnyClient() throws {
        let clients = AIProviderCatalog.all.map(\.id)
        for client in clients {
            let event = try wire(
                [
                    "model": "deepseek-v3.2",
                    "provider_id": "deepseek",
                    "prompt": "SYNTHETIC-PROMPT",
                    "message": "SYNTHETIC-MESSAGE",
                    "response": "SYNTHETIC-ANSWER",
                    "tool_input": "rm -rf /synthetic",
                    "notification": "SYNTHETIC-NOTIFICATION",
                    "transcript_path": "/synthetic/transcript.jsonl",
                    "cookie": "SYNTHETIC-COOKIE",
                    "api_key": "SYNTHETIC-KEY",
                    "totally_unknown_field": "SYNTHETIC-UNKNOWN",
                ], provider: client)
            XCTAssertEqual(event.provider, client)
            let encoded = try JSONEncoder().encode(event)
            let text = String(decoding: encoded, as: UTF8.self)
            for forbidden in [
                "SYNTHETIC-PROMPT", "SYNTHETIC-MESSAGE", "SYNTHETIC-ANSWER",
                "SYNTHETIC-NOTIFICATION", "SYNTHETIC-COOKIE", "SYNTHETIC-KEY",
                "SYNTHETIC-UNKNOWN", "transcript", "rm -rf",
            ] {
                XCTAssertFalse(text.contains(forbidden), "\(client): \(forbidden)")
            }
            let keys = Set(
                try XCTUnwrap(
                    JSONSerialization.jsonObject(with: encoded) as? [String: Any]
                ).keys)
            XCTAssertTrue(keys.isSubset(of: Self.allowedWireKeys), "\(client): \(keys)")
            let modelKeyProviders: Set<String> = [
                "qwen-code", "opencode", "mimo-code", "muse-code",
                "claude-code", "codex", "cursor",
            ]
            if modelKeyProviders.contains(client) {
                XCTAssertEqual(event.modelID, "deepseek-v3.2", "\(client)")
            } else {
                XCTAssertNil(event.modelID, "\(client) must not supply model evidence")
            }

            // And nothing content-shaped reaches the domain observation either.
            let session = try HookEventMapper.sessionEvent(
                from: event, receivedAt: Date(timeIntervalSince1970: 1_000))
            let observed = Mirror(reflecting: session.observation)
                .children.compactMap { $0.value as? String }
            for value in observed {
                XCTAssertFalse(value.contains("SYNTHETIC-"), "\(client): \(value)")
            }
        }
    }
}
