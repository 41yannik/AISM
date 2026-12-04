import Foundation
import DomainCore
import SessionSourceKit
import UIModel

/// Resolves allowlisted chat / thread titles for visible sessions at
/// projection time. No MonitorState migration: re-reads provider files when
/// the session fingerprint changes.
///
/// Privacy: only dedicated title fields via SessionSourceKit readers
/// (`aiTitle`, `generated_title`, `thread_name`, OpenCode `session.title`).
/// Never `firstPrompt`, history `display`, or `session_summary`.
public final class SessionLabelResolver: SessionLabelProviding {
    private let home: URL
    private let fileSystem: LocalFileSystem
    private let cache = SessionLabelCache()

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileSystem: LocalFileSystem = .live
    ) {
        self.home = home
        self.fileSystem = fileSystem
    }

    public func labels(for sessions: [EffectiveSession]) -> [String: String] {
        // Per-provider indexes once per tick (files are small).
        let codexIndex: [String: String]? =
            sessions.contains(where: { $0.key.provider == "codex" })
            ? CodexSessionLabelReader.index(
                from: home.appendingPathComponent(".codex/session_index.jsonl"),
                fileSystem: fileSystem)
            : nil
        let kimiIndex: [String: String]? =
            sessions.contains(where: { $0.key.provider == "kimi-code" })
            ? KimiSessionLabelReader.index(
                from: home.appendingPathComponent(".kimi-code/session_index.jsonl"),
                fileSystem: fileSystem)
            : nil

        return cache.labels(for: sessions) { session in
            self.resolve(session, codexIndex: codexIndex, kimiIndex: kimiIndex)?.text
        }
    }

    /// Test and diagnostics access to the memo hit rate.
    public var cacheHitRate: Double { cache.hitRate }

    public func invalidate() {
        cache.invalidate()
    }

    private func resolve(
        _ session: EffectiveSession,
        codexIndex: [String: String]?,
        kimiIndex: [String: String]?
    ) -> SessionDisplayLabel? {
        let sessionID = session.key.providerSessionID
        guard Self.isSafeSessionIDForPath(sessionID) else { return nil }
        switch session.key.provider {
        case "claude-code":
            return resolveClaude(session)
        case "grok":
            return resolveGrok(session)
        case "codex":
            guard let index = codexIndex else { return nil }
            return CodexSessionLabelReader.label(
                sessionID: sessionID,
                in: index)
        case "kimi-code":
            guard let index = kimiIndex else { return nil }
            return KimiSessionLabelReader.label(
                sessionID: sessionID,
                in: index,
                fileSystem: fileSystem)
        default:
            guard let member = AIProviderCatalog.openCodeFamilyMember(session.key.provider) else {
                return nil
            }
            return resolveOpenCode(session, member: member)
        }
    }

    private static func isSafeSessionIDForPath(_ sessionID: String) -> Bool {
        !sessionID.isEmpty
            && sessionID != "."
            && sessionID != ".."
            && !sessionID.contains("..")
            && !sessionID.contains("/")
            && !sessionID.contains("\\")
    }

    private func resolveOpenCode(
        _ session: EffectiveSession, member: OpenCodeFamilyMember
    ) -> SessionDisplayLabel? {
        OpenCodeSessionLabelReader.read(
            databaseURL: OpenCodeSessionLabelReader.databaseURL(home: home, member: member),
            sessionID: session.key.providerSessionID)
    }

    private func resolveClaude(_ session: EffectiveSession) -> SessionDisplayLabel? {
        let cwd = pathForClaude(session)
        guard !cwd.isEmpty,
            let url = ClaudeCodeLocalSource.transcriptURL(
                home: home,
                sessionID: session.key.providerSessionID,
                cwd: cwd,
                fileSystem: fileSystem)
        else { return nil }
        return ClaudeSessionLabelReader.read(
            transcriptURL: url,
            fileSystem: fileSystem)
    }

    private func resolveGrok(_ session: EffectiveSession) -> SessionDisplayLabel? {
        let cwd = pathForGrok(session)
        guard !cwd.isEmpty,
            let summary = GrokSessionLabelReader.validatedSummaryURL(
                home: home,
                cwd: cwd,
                sessionID: session.key.providerSessionID)
        else { return nil }
        return GrokSessionLabelReader.read(
            summaryURL: summary,
            fileSystem: fileSystem)
    }

    /// Prefer workspace root when set; fall back to cwd (Claude slug / Grok path).
    private func pathForClaude(_ session: EffectiveSession) -> String {
        let root = session.workspaceRoot?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !root.isEmpty { return root }
        return session.cwd.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func pathForGrok(_ session: EffectiveSession) -> String {
        // Grok roster stores the session cwd; workspaceRoot is often the same.
        let cwd = session.cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cwd.isEmpty { return cwd }
        return session.workspaceRoot?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
