import XCTest
import DomainCore
import HookContract
@testable import InstallerKit

/// Executes the generated ES module with owned synthetic inputs and a local
/// stub relay. These contracts do not stand in for native client acceptance.
final class OpenCodePluginEventSequenceTests: XCTestCase {
    @discardableResult
    /// `copies` loads the generated module that many times under separate
    /// file names, so each copy keeps its own state and sees every event.
    /// With more than one copy, each copy relays with its own `--socket`
    /// tag, and `streamOf(copy)` returns what that copy alone relayed.
    private func execute(copies: Int = 1, _ assertions: String) throws -> [Data] {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-opencode-events-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let capture = root.appendingPathComponent("relay.jsonl")
        let copyCapture = root.appendingPathComponent("relay-copies.txt")
        let relay = root.appendingPathComponent("relay-stub")
        let captureLiteral = String(decoding: try JSONEncoder().encode(capture.path), as: UTF8.self)
        let copyCaptureLiteral = String(decoding: try JSONEncoder().encode(copyCapture.path), as: UTF8.self)
        let relayLiteral = String(decoding: try JSONEncoder().encode(relay.path), as: UTF8.self)
        let stub = """
            import assert from "node:assert/strict";
            import { appendFileSync } from "node:fs";
            export default (executable, args, options) => {
              assert.equal(executable, \(relayLiteral));
              const copy = \(copies) === 1 ? "copy-1" : args[3];
              assert.deepEqual(args, \(copies) === 1
                ? ["--provider", "opencode"] : ["--provider", "opencode", "--socket", copy]);
              assert.match(copy, /^copy-[0-9]+$/);
              assert.equal(options.timeout, 800);
              assert.equal(typeof options.input, "string");
              const payload = JSON.parse(options.input);
              assert.equal(typeof payload.session_id, "string");
              assert.equal(typeof payload.hook_event_name, "string");
              appendFileSync(\(captureLiteral), JSON.stringify(payload) + "\\n");
              appendFileSync(\(copyCaptureLiteral), copy + "\\n");
              return { status: 0 };
            };
            """
        try Data(stub.utf8).write(to: root.appendingPathComponent("relay-stub.mjs"))
        for copy in 1...copies {
            let arguments = copies == 1 ? [] : ["--socket", "copy-\(copy)"]
            try Data(
                OpenCodePluginInstaller.pluginContent(
                    relayInvocation: RelayInvocation(executable: relay.path, arguments: arguments)
                ).utf8
            ).write(to: root.appendingPathComponent("plugin-\(copy).mjs"))
        }
        let runner = root.appendingPathComponent("runner.mjs")
        let script = """
            import assert from "node:assert/strict";
            import { existsSync, readFileSync } from "node:fs";
            import childProcess from "node:child_process";
            import { syncBuiltinESMExports } from "node:module";
            import relayStub from "./relay-stub.mjs";
            // Bind the generated module's actual native import to an owned,
            // deterministic relay boundary; native delivery is a separate gate.
            const relayErrors = [];
            childProcess.spawnSync = (...args) => {
              try { return relayStub(...args); }
              catch (error) { relayErrors.push(error); throw error; }
            };
            syncBuiltinESMExports();
            const loaded = [];
            for (let copy = 1; copy <= \(copies); copy++) {
              const { default: plugin } = await import("./plugin-" + copy + ".mjs");
              loaded.push(await plugin());
            }
            const hooks = loaded[0];
            assert.equal(process.version, "v22.18.0", "required test runtime must match CI pin");
            const events = () => existsSync(\(captureLiteral))
              ? readFileSync(\(captureLiteral), "utf8").trim().split("\\n").filter(Boolean).map(JSON.parse) : [];
            const names = () => events().map(e => e.hook_event_name);
            const streamOf = copy => {
              const tags = existsSync(\(copyCaptureLiteral))
                ? readFileSync(\(copyCaptureLiteral), "utf8").trim().split("\\n") : [];
              assert.equal(tags.length, events().length, "every relayed event carries its copy");
              return events().filter((_, i) => tags[i] === "copy-" + copy)
                .map(e => e.session_id + ":" + e.hook_event_name);
            };
            const emit = async (type, properties) => {
              for (const hooks of loaded) await hooks.event({event: {type, properties}});
            };
            const user = (sessionID, id, created) => ({sessionID, id, role: "user", time: {created}});
            const turn = async (sessionID, id, created) => {
              for (const hooks of loaded) {
                assert.equal(typeof hooks["chat.message"], "function", "documented new-message hook required");
                await hooks["chat.message"]({sessionID, messageID: id}, {message: user(sessionID, id, created)});
              }
            };
            const assistant = async (sessionID, parentID, error, completed = 20, finish = "stop") =>
              emit("message.updated", {info: {sessionID, id: "assistant-" + parentID, role: "assistant",
                parentID, time: {created: 10, completed}, finish, ...(error ? {error} : {})}});
            \(assertions)
            assert.equal(relayErrors.length, 0, "relay boundary assertion was swallowed by best-effort delivery");
            """
        try Data(script.utf8).write(to: runner)
        // nosemgrep: aism-process-construction -- test runs node on a test-written script
        let process = Process()
        // nosemgrep: aism-process-runs-shell-or-interpreter -- test runs the installed OpenCode plugin under node; the script file is written by the test itself
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["node", runner.path]
        process.currentDirectoryURL = root
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        let completed = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in completed.signal() }
        try process.run()
        if completed.wait(timeout: .now() + 15) == .timedOut {
            process.terminate()
            XCTFail("generated-plugin execution exceeded its bounded test deadline")
        }
        process.waitUntilExit()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 0, text)
        guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: capture.path) else { return [] }
        return try String(contentsOf: capture, encoding: .utf8).split(separator: "\n").map { Data($0.utf8) }
    }

    private func assertProjected(_ payloads: [Data], activity: ActivityState, sessionID: String = "s") throws {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        var state = MonitorState.empty
        for (index, payload) in payloads.enumerated() {
            let now = base.addingTimeInterval(Double(index))
            let wire = try HookEventMapper.wireEvent(
                hookJSON: payload, provider: "opencode",
                eventID: "event-\(index)", observedAt: now, tty: nil, parentPID: nil, processTree: [])
            state = Reducer.reduce(state, try HookEventMapper.sessionEvent(from: wire, receivedAt: now))
        }
        let key = SessionKey(provider: "opencode", providerSessionID: sessionID)
        let record = try XCTUnwrap(state.sessions[key.storageKey])
        let now = base.addingTimeInterval(Double(payloads.count))
        XCTAssertEqual(SessionProjector.project(record, now: now).activity, activity)
        XCTAssertEqual(SessionProjector.projectLegacy(record, now: now).activity, activity)
    }

    func testFailureAndAbortSurviveIdleAndRepeatedBusy() throws {
        let payloads = try execute(
            """
            await emit("session.created", {info: {id: "s", directory: "/fixture"}});
            await emit("session.error", {sessionID: "s", error: {name: "APIError"}});
            await emit("session.status", {sessionID: "s", status: {type: "busy"}});
            await emit("session.idle", {sessionID: "s"});
            await emit("session.status", {sessionID: "s", status: {type: "idle"}});
            await emit("permission.updated", {sessionID: "s"});
            await emit("permission.replied", {sessionID: "s"});
            assert.deepEqual(names(), ["SessionStart", "StopFailure"]);
            await emit("session.created", {info: {id: "abort"}});
            await emit("session.error", {sessionID: "abort", error: {name: "MessageAbortedError"}});
            await emit("session.idle", {sessionID: "abort"});
            await emit("permission.replied", {sessionID: "abort"});
            assert.deepEqual(names().slice(2), ["SessionStart", "Interrupt"]);
            await turn("permission", "u1", 1);
            await emit("permission.updated", {sessionID: "permission"});
            await emit("permission.replied", {sessionID: "permission"});
            assert.deepEqual(names().slice(-3), ["UserPromptSubmit", "PermissionRequest", "PermissionResult"]);
            """)
        try assertProjected(payloads, activity: .error)
        try assertProjected(payloads, activity: .needsInput(.interrupted), sessionID: "abort")
    }

    func testUncorrelatedIdleCannotInventSuccessfulCompletion() throws {
        let payloads = try execute(
            """
            await emit("session.created", {info: {id: "s"}});
            await turn("s", "u1", 1);
            await emit("session.status", {sessionID: "s", status: {type: "busy"}});
            await emit("session.idle", {sessionID: "s"});
            await emit("session.status", {sessionID: "s", status: {type: "idle"}});
            assert.deepEqual(names(), ["SessionStart", "UserPromptSubmit", "StatusUnknown"]);
            """)
        try assertProjected(payloads, activity: .unknown)
    }

    func testVerifiedTurnsAndLateOldTurnErrorsRemainIndependentAcrossSessions() throws {
        try execute(
            """
            await turn("s", "u1", 1);
            await assistant("s", "u1", {name: "APIError"});
            await assistant("s", "u1", {name: "APIError"});
            await emit("session.idle", {sessionID: "s"});
            await turn("other", "v1", 1);
            await assistant("other", "v1", {name: "MessageAbortedError"});
            await turn("s", "u2", 2);
            await assistant("s", "u1", {name: "APIError"});
            await emit("message.updated", {info: user("s", "u1", 1)});
            await emit("session.status", {sessionID: "s", status: {type: "busy"}});
            assert.deepEqual(names(), ["UserPromptSubmit", "StopFailure", "UserPromptSubmit", "Interrupt", "UserPromptSubmit"]);
            assert.ok(events().every(e => ["s", "other"].includes(e.session_id)));
            """)
    }

    func testCorrelatedSuccessNeedsIdleAndCanFollowFailedOrInterruptedTurn() throws {
        let payloads = try execute(
            """
            await turn("s", "u1", 1);
            await assistant("s", "u1", {name: "APIError"});
            await turn("s", "u2", 2);
            await assistant("s", "u2", null);
            assert.ok(!names().includes("Stop"), "completion alone is not turn completion");
            await emit("session.idle", {sessionID: "s"});
            await emit("session.idle", {sessionID: "s"});
            await assistant("s", "u2", {name: "MessageAbortedError"});
            await turn("s", "u3", 3);
            await assistant("s", "u2", {name: "APIError"});
            await assistant("s", "u3", null);
            await emit("session.status", {sessionID: "s", status: {type: "idle"}});
            assert.deepEqual(names(), ["UserPromptSubmit", "StopFailure", "UserPromptSubmit", "Stop", "Interrupt", "UserPromptSubmit", "Stop"]);
            """)
        try assertProjected(payloads, activity: .turnFinished)
    }

    func testToolUnknownLengthFilterAndIncompleteAssistantCannotBecomeSuccess() throws {
        try execute(
            """
            for (const finish of ["tool-calls", "unknown", "length", "content-filter", undefined]) {
              const id = String(finish);
              await turn(id, "u1", 1);
              await assistant(id, "u1", null, 20, finish === undefined ? null : finish);
              await emit("session.idle", {sessionID: id});
            }
            await turn("incomplete", "u1", 1);
            await assistant("incomplete", "u1", null, null);
            await emit("session.idle", {sessionID: "incomplete"});
            await turn("uncorrelated", "u1", 1);
            await assistant("uncorrelated", "wrong-parent", null);
            await emit("session.idle", {sessionID: "uncorrelated"});
            assert.ok(!names().includes("Stop"));
            """)
    }

    func testUnscopedErrorDuringNewTurnIsPreservedWithoutGuessingItsTurn() throws {
        try execute(
            """
            await turn("s", "u1", 1);
            await assistant("s", "u1", {name: "APIError"});
            await turn("s", "u2", 2);
            // SDK session.error supplies no parentID. Even if this is delayed from
            // u1, attributing it to u1 would require evidence this input lacks.
            await emit("session.error", {sessionID: "s", error: {name: "APIError"}});
            await assistant("s", "u2", null);
            await emit("session.idle", {sessionID: "s"});
            assert.deepEqual(names(), ["UserPromptSubmit", "StopFailure", "UserPromptSubmit", "StopFailure"]);
            """)
    }

    func testMetadataAndTurnsShareBoundAndEvictedIdleCannotFinish() throws {
        try execute(
            """
            await emit("session.created", {info: {id: "old", directory: "/old"}});
            await turn("old", "u1", 1);
            await assistant("old", "u1", null);
            for (let index = 0; index < 100; index++) {
              await emit("session.updated", {info: {id: "s" + index, directory: "/fixture"}});
            }
            await emit("session.idle", {sessionID: "old"});
            assert.ok(!names().includes("Stop"));
            await turn("old", "u1", 1);
            assert.equal(events().at(-1).cwd, undefined);
            """)
    }

    func testUnverifiedBusyAfterStateEvictionCannotClearMonitorTerminalOutcome() throws {
        let payloads = try execute(
            """
            await emit("session.created", {info: {id: "s"}});
            await emit("session.error", {sessionID: "s", error: {name: "APIError"}});
            for (let index = 0; index < 100; index++) {
              await emit("session.updated", {info: {id: "other-" + index}});
            }
            await emit("permission.updated", {sessionID: "s"});
            await emit("permission.replied", {sessionID: "s"});
            await emit("session.status", {sessionID: "s", status: {type: "busy"}});
            await emit("session.status", {sessionID: "s", status: {type: "busy"}});
            await emit("session.idle", {sessionID: "s"});
            assert.deepEqual(names(), ["SessionStart", "StopFailure", "StatusUnknown"]);
            """)
        try assertProjected(payloads, activity: .error)
    }

    func testStandaloneUserReplayAfterEvictionCannotResetOutcomeButRealChatRecovers() throws {
        let payloads = try execute(
            """
            await turn("s", "u1", 1);
            await assistant("s", "u1", {name: "APIError"});
            for (let index = 0; index < 100; index++) {
              await emit("session.updated", {info: {id: "evict-" + index}});
            }
            await emit("message.updated", {info: user("s", "u1", 1)});
            await emit("message.updated", {info: user("s", "historical-update", 5)});
            await emit("session.status", {sessionID: "s", status: {type: "busy"}});
            await emit("session.idle", {sessionID: "s"});
            assert.deepEqual(names(), ["UserPromptSubmit", "StopFailure", "StatusUnknown"]);
            await turn("s", "genuine-new", 6);
            await assistant("s", "genuine-new", null);
            await emit("session.idle", {sessionID: "s"});
            assert.deepEqual(names().slice(-2), ["UserPromptSubmit", "Stop"]);
            """)
        try assertProjected(Array(payloads.prefix(3)), activity: .error)
        try assertProjected(payloads, activity: .turnFinished)
    }

    func testFreshProducerCannotTreatStandaloneUserUpdateAsNewTurn() throws {
        let payloads = try execute(
            """
            await emit("message.updated", {info: user("s", "historical", 1)});
            await assistant("s", "historical", null);
            await emit("session.idle", {sessionID: "s"});
            await emit("message.updated", {info: user("s", "later-historical", 5)});
            await assistant("s", "later-historical", null);
            await emit("session.status", {sessionID: "s", status: {type: "busy"}});
            await emit("session.idle", {sessionID: "s"});
            assert.deepEqual(names(), ["StatusUnknown"]);
            await turn("s", "genuine-new", 6);
            // The source triggers chat.message before publishing message.updated.
            await emit("message.updated", {info: user("s", "genuine-new", 6)});
            await assistant("s", "genuine-new", null);
            await emit("message.updated", {info: user("s", "unattributed-newer-update", 100)});
            await emit("session.idle", {sessionID: "s"});
            assert.deepEqual(names(), ["StatusUnknown", "UserPromptSubmit", "Stop"]);
            """)
        try assertProjected(payloads, activity: .turnFinished)
    }

    func testMessageIdentityConflictsAndMissingErrorCannotCreateOutcomes() throws {
        try execute(
            """
            await turn("s", "u1", 1);
            await emit("message.updated", {sessionID: "other", info: user("s", "u2", 2)});
            await emit("message.updated", {info: user("s", "conflicting", 1)});
            await assistant("s", "u2", {name: "APIError"});
            await emit("session.error", {sessionID: "s"});
            await emit("session.error", {error: {name: "APIError"}});
            await emit("session.idle", {sessionID: "s"});
            assert.deepEqual(names(), ["UserPromptSubmit", "StatusUnknown"]);
            """)
    }

    func testConflictingOrMissingTurnTimeAndUnclassifiedErrorSuspendSuccess() throws {
        try execute(
            """
            for (const variant of ["equal-time", "missing-time", "missing-error-name"]) {
              await turn(variant, "u1", 1);
              await assistant(variant, "u1", null);
              if (variant === "equal-time") {
                await hooks["chat.message"]({sessionID: variant, messageID: "conflict"},
                  {message: user(variant, "conflict", 1)});
              } else if (variant === "missing-time") {
                await hooks["chat.message"]({sessionID: variant, messageID: "unknown"},
                  {message: user(variant, "unknown", undefined)});
              } else {
                await emit("session.error", {sessionID: variant, error: {}});
              }
              await assistant(variant, "u1", null);
              await emit("session.idle", {sessionID: variant});
              assert.ok(!events().some(e => e.session_id === variant && e.hook_event_name === "Stop"));
              await turn(variant, "u2", 2);
              await assistant(variant, "u2", null);
              await emit("session.idle", {sessionID: variant});
              assert.equal(events().at(-1).hook_event_name, "Stop");
            }
            """)
    }

    func testAssistantOrderingConflictAndLaterToolStepCannotReuseOldSuccessCandidate() throws {
        try execute(
            """
            await turn("s", "u1", 1);
            await assistant("s", "u1", null);
            await emit("message.updated", {info: {sessionID: "s", id: "conflicting-assistant",
              role: "assistant", parentID: "u1", time: {created: 10, completed: 20}, finish: "stop"}});
            await assistant("s", "u1", null);
            await emit("session.idle", {sessionID: "s"});
            assert.ok(!names().includes("Stop"));
            await emit("message.updated", {info: {sessionID: "s", id: "new-tool-step",
              role: "assistant", parentID: "u1", time: {created: 11, completed: 20}, finish: "tool-calls"}});
            await assistant("s", "u1", null);
            await emit("session.idle", {sessionID: "s"});
            assert.ok(!names().includes("Stop"));
            await emit("message.updated", {info: {sessionID: "s", id: "final-assistant",
              role: "assistant", parentID: "u1", time: {created: 12, completed: 20}, finish: "stop"}});
            await emit("session.idle", {sessionID: "s"});
            assert.equal(names().at(-1), "Stop");
            """)
    }

    func testNoContentPropertiesAreReadOrRelayed() throws {
        try execute(
            """
            const forbidden = () => { throw Error("content field accessed"); };
            const message = user("s", "u1", 1);
            for (const key of ["summary", "system", "tools", "parts", "text", "content"]) {
              Object.defineProperty(message, key, {get: forbidden});
            }
            const result = {message};
            Object.defineProperty(result, "parts", {get: forbidden});
            await hooks["chat.message"]({sessionID: "s", messageID: "u1"}, result);
            await assistant("s", "u1", {name: "APIError", data: {message: "PRIVATE_CANARY"}});
            assert.ok(!JSON.stringify(events()).includes("PRIVATE_CANARY"));
            for (const payload of events()) {
              assert.ok(Object.keys(payload).every(k => ["hook_event_name", "session_id", "cwd", "model"].includes(k)));
            }
            """)
    }

    func testDeletedSessionRetiresTurnAndMetadata() throws {
        try execute(
            """
            await emit("session.created", {info: {id: "s", directory: "/old"}});
            await emit("session.updated", {info: {id: "s", model: {id: "zhipu/glm-4"}}});
            await turn("s", "u1", 1);
            await assistant("s", "u1", {name: "APIError"});
            await emit("session.deleted", {info: {id: "s"}});
            await turn("s", "u1", 1);
            assert.equal(names().at(-1), "UserPromptSubmit");
            assert.equal(events().at(-1).cwd, undefined);
            assert.equal(events().at(-1).model, undefined);
            """)
    }

    /// PA-02 (2026-09-14): with four pre-v5 AISM plugin copies loaded, an
    /// abort at a pending permission ended as `turnFinished`, and a DeepSeek
    /// `session.error` was overwritten by the idles after it. This replay is
    /// reconstructed from the PA-02 report, not captured from OpenCode: a
    /// control session and a permission session in one directory, a one-time
    /// approval, a second turn aborted at its pending permission, and a
    /// failed DeepSeek turn, relayed by four copies of the current plugin.
    /// The abort signal shapes follow the plugin's own error mapping; without
    /// an explicit abort signal the outcome stays unknown, never finished.
    /// Pre-v5 copies left in the autoload directory still send `Stop` on
    /// idle; that path belongs to the open historical duplicate migration.
    func testPA02ReconstructedAbortAndErrorSequenceWithFourPluginCopies() throws {
        let abortedAssistant = #"await assistant("perm", "p2", {name: "MessageAbortedError"});"#
        let abortedSession =
            #"await emit("session.error", {sessionID: "perm", error: {name: "MessageAbortedError"}});"#
        let shapes: [(name: String, signal: String, activity: ActivityState)] = [
            ("aborted assistant message", abortedAssistant, .needsInput(.interrupted)),
            ("aborted session error", abortedSession, .needsInput(.interrupted)),
            ("both abort signals", abortedAssistant + "\n" + abortedSession, .needsInput(.interrupted)),
            ("no abort signal", "", .unknown),
        ]
        for shape in shapes {
            try XCTContext.runActivity(named: shape.name) { _ in
                let payloads = try execute(
                    copies: 4,
                    """
                    for (const id of ["control", "perm"]) {
                      await emit("session.created", {info: {id, directory: "/fixture"}});
                    }
                    await turn("control", "c1", 1);
                    await turn("perm", "p1", 1);
                    await emit("permission.updated", {sessionID: "perm"});
                    await assistant("control", "c1", null);
                    await emit("session.idle", {sessionID: "control"});
                    await emit("session.status", {sessionID: "control", status: {type: "idle"}});
                    await emit("permission.replied", {sessionID: "perm"});
                    await emit("session.status", {sessionID: "perm", status: {type: "busy"}});
                    await assistant("perm", "p1", null, 20, "tool-calls");
                    await assistant("perm", "p1", null);
                    await emit("session.idle", {sessionID: "perm"});
                    await turn("perm", "p2", 2);
                    await emit("session.status", {sessionID: "perm", status: {type: "busy"}});
                    await emit("permission.updated", {sessionID: "perm"});
                    await emit("permission.replied", {sessionID: "perm"});
                    \(shape.signal)
                    await emit("session.idle", {sessionID: "perm"});
                    await emit("session.status", {sessionID: "perm", status: {type: "idle"}});
                    await emit("session.created", {info: {id: "deepseek", directory: "/fixture"}});
                    await turn("deepseek", "d1", 1);
                    await emit("session.status", {sessionID: "deepseek", status: {type: "busy"}});
                    await emit("session.error", {sessionID: "deepseek", error: {name: "APIError"}});
                    await emit("session.idle", {sessionID: "deepseek"});
                    await emit("session.idle", {sessionID: "deepseek"});
                    await emit("session.status", {sessionID: "deepseek", status: {type: "idle"}});
                    const of = id => events().filter(e => e.session_id === id).map(e => e.hook_event_name);
                    const second = of("perm").slice(of("perm").lastIndexOf("UserPromptSubmit") + 1);
                    assert.ok(!second.includes("Stop"), "aborted turn finished: " + second);
                    assert.ok(!of("deepseek").includes("Stop"), "failed turn finished: " + of("deepseek"));
                    assert.equal(streamOf(1).filter(n => n === "control:Stop").length, 1);
                    for (let copy = 2; copy <= 4; copy++) {
                      assert.deepEqual(streamOf(copy), streamOf(1), "copy " + copy + " relayed a different stream");
                    }
                    """)
                try assertProjected(payloads, activity: .turnFinished, sessionID: "control")
                try assertProjected(payloads, activity: shape.activity, sessionID: "perm")
                try assertProjected(payloads, activity: .error, sessionID: "deepseek")
            }
        }
    }
}
