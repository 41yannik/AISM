import XCTest
import DomainCore
import UIModel
@testable import AppCore
@testable import SessionSourceKit

final class SessionLabelResolverTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 2_000_000)

    private func makeHome() throws -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-label-\(UUID().uuidString)", isDirectory: true)
    }

    private func session(
        provider: String,
        id: String,
        cwd: String
    ) -> EffectiveSession {
        EffectiveSession(
            key: SessionKey(provider: provider, providerSessionID: id),
            cwd: cwd, workspaceRoot: cwd, tty: nil, parentPID: nil, processTree: [],
            activity: .working, attention: .seen, confidence: .exact, lifecycle: .live,
            activityChangedAt: base, lastObservedAt: base, closedAt: nil, startedAt: base,
            firstPromptAt: base.addingTimeInterval(-30))
    }

    func testClaudeAndGrokAndCodexLabelsFromAllowlistedFiles() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        let cwd = "/Users/dev/AISM"

        // Claude transcript with ai-title only (no message fields required for decode).
        let slug = ClaudeCodeLocalSource.slug(for: cwd)
        let claudeDir =
            home
            .appendingPathComponent(".claude/projects/\(slug)", isDirectory: true)
        try fm.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let claudeID = "claude-sess-1"
        let claudeLine = #"{"type":"ai-title","aiTitle":"Refactor hover card"}"# + "\n"
        try Data(claudeLine.utf8).write(
            to: claudeDir.appendingPathComponent("\(claudeID).jsonl"))

        // Grok summary with generated_title only.
        let grokID = "grok-sess-1"
        let summaryURL = GrokSessionLabelReader.summaryURL(
            home: home, cwd: cwd, sessionID: grokID)
        try fm.createDirectory(
            at: summaryURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data(#"{"generated_title":"Grok chat title"}"#.utf8)
            .write(to: summaryURL)

        // Codex index exact join.
        let codexDir = home.appendingPathComponent(".codex", isDirectory: true)
        try fm.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let codexID = "codex-thread-1"
        let indexLine = #"{"id":"\#(codexID)","thread_name":"Codex thread label"}"# + "\n"
        try Data(indexLine.utf8).write(
            to: codexDir.appendingPathComponent("session_index.jsonl"))

        let resolver = SessionLabelResolver(home: home, fileSystem: .live)
        let sessions = [
            session(provider: "claude-code", id: claudeID, cwd: cwd),
            session(provider: "grok", id: grokID, cwd: cwd),
            session(provider: "codex", id: codexID, cwd: cwd),
            session(provider: "unknown-provider", id: "x", cwd: cwd),
        ]
        let labels = resolver.labels(for: sessions)
        XCTAssertEqual(
            labels[SessionKey(provider: "claude-code", providerSessionID: claudeID).storageKey],
            "Refactor hover card")
        XCTAssertEqual(
            labels[SessionKey(provider: "grok", providerSessionID: grokID).storageKey],
            "Grok chat title")
        XCTAssertEqual(
            labels[SessionKey(provider: "codex", providerSessionID: codexID).storageKey],
            "Codex thread label")
        XCTAssertNil(
            labels[SessionKey(provider: "unknown-provider", providerSessionID: "x").storageKey])
    }

    /// Providers without an allowlisted title field must never show a chat
    /// label. Qwen Code is a real local source but has no title reader;
    /// DeepSeek and GLM are declared and read nothing.
    func testQwenAndDeclaredProvidersHaveNoChatLabel() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let cwd = "/Users/dev/AISM"
        let resolver = SessionLabelResolver(home: home, fileSystem: .live)
        let sessions = [
            session(provider: "qwen-code", id: "q1", cwd: cwd),
            session(provider: "deepseek", id: "d1", cwd: cwd),
            session(provider: "glm", id: "g1", cwd: cwd),
        ]
        let labels = resolver.labels(for: sessions)
        XCTAssertTrue(labels.isEmpty, "no provider here may expose a chat label: \(labels)")
    }

    /// Kimi's `state.json.title` is the first prompt when `isCustomTitle` is
    /// false; only a user-set custom title is a safe, dedicated title. The
    /// auto-set title (and `lastPrompt`) must never leak into the chat label.
    func testKimiCustomTitleOnlyWhenUserSet() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default

        func writeState(_ id: String, title: String, custom: Bool) throws -> String {
            let dir = home.appendingPathComponent(
                ".kimi-code/sessions/wd_x/\(id)", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let state: [String: Any] = [
                "title": title, "isCustomTitle": custom, "lastPrompt": "LEAK-PROMPT",
            ]
            try JSONSerialization.data(withJSONObject: state)
                .write(to: dir.appendingPathComponent("state.json"))
            return dir.path
        }

        let autoDir = try writeState("auto", title: "LEAK-FIRST-PROMPT", custom: false)
        let customDir = try writeState("custom", title: "Mein custom Titel", custom: true)

        let indexDir = home.appendingPathComponent(".kimi-code", isDirectory: true)
        try fm.createDirectory(at: indexDir, withIntermediateDirectories: true)
        let index =
            #"{"sessionId":"auto","sessionDir":"\#(autoDir)"}"# + "\n"
            + #"{"sessionId":"custom","sessionDir":"\#(customDir)"}"# + "\n"
        try Data(index.utf8).write(to: indexDir.appendingPathComponent("session_index.jsonl"))

        let resolver = SessionLabelResolver(home: home, fileSystem: .live)
        let labels = resolver.labels(for: [
            session(provider: "kimi-code", id: "auto", cwd: "/x"),
            session(provider: "kimi-code", id: "custom", cwd: "/x"),
        ])

        XCTAssertNil(
            labels[SessionKey(provider: "kimi-code", providerSessionID: "auto").storageKey],
            "auto-set title is the first prompt and must not leak")
        XCTAssertEqual(
            labels[SessionKey(provider: "kimi-code", providerSessionID: "custom").storageKey],
            "Mein custom Titel")
    }

    func testPipelineInjectsChatIntoDetail() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let cwd = "/tmp/proj"
        let id = "s-pipe"
        let slug = ClaudeCodeLocalSource.slug(for: cwd)
        let dir = home.appendingPathComponent(
            ".claude/projects/\(slug)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try (Data(#"{"type":"ai-title","aiTitle":"Pipe title"}"#.utf8) + Data([0x0A]))
            .write(to: dir.appendingPathComponent("\(id).jsonl"))

        let resolver = SessionLabelResolver(home: home, fileSystem: .live)
        let pipeline = SessionDisplayProjectionPipeline(sessionLabelProvider: resolver)

        var state = MonitorState.empty
        let key = SessionKey(provider: "claude-code", providerSessionID: id)
        let at = base
        state.sessions[key.storageKey] = SessionRecordV3(
            identity: SessionIdentity(key: key, process: nil),
            evidence: SessionEvidence(
                providerStatus: ProviderStatusEvidence(
                    activity: .working, source: .localStore, confidence: .exact,
                    observedAt: at, activitySince: at, ingestSequence: 1, terminal: false),
                liveness: LivenessEvidence(assessment: .live, source: .localStore, observedAt: at),
                attention: AttentionEvidence(state: .seen, source: .localStore, observedAt: at),
                windowBinding: nil,
                metadata: MetadataEvidence(
                    cwd: cwd, tty: nil, parentPID: nil, processTree: [],
                    lastObservedAt: at, closedAt: nil,
                    firstPromptAt: at.addingTimeInterval(-10),
                    providerVersion: nil)),
            history: BoundedEventHistory(entries: []))

        let projection = pipeline.project(state, mode: .legacy, now: at)
        XCTAssertEqual(projection.rows.count, 1)
        let values = Dictionary(
            uniqueKeysWithValues:
                projection.rows[0].detail.lines.map { ($0.label, $0.value) })
        XCTAssertEqual(values["Chat"], "Pipe title")
        XCTAssertEqual(values["Projekt"], "proj")
    }
}
