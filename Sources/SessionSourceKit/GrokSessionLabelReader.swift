import Foundation

/// Reads the allowlisted Grok chat title from `summary.json`.
///
/// Source of truth: `generated_title` in
/// `~/.grok/sessions/<url-encoded-cwd>/<session_id>/summary.json`
/// (sibling of `events.jsonl`). The reader never decodes `session_summary`,
/// chat history, or other free-text narrative fields — only `generated_title`.
///
/// Path resolution stays with the caller (same session directory as
/// `GrokLocalSource` events resolution). Cap file reads with `readSmallFile`.
public enum GrokSessionLabelReader {

    /// Modest bound for `summary.json` (measured summaries are small JSON).
    public static let maxSummaryBytes = 64 * 1024

    /// Only the named title key. Unknown JSON keys are ignored by the decoder.
    private struct SummaryTitle: Decodable {
        let generatedTitle: String?

        enum CodingKeys: String, CodingKey {
            case generatedTitle = "generated_title"
        }
    }

    /// `summary.json` next to `events.jsonl` under a known session directory.
    public static func summaryURL(sessionDirectory: URL) -> URL {
        sessionDirectory.appendingPathComponent("summary.json")
    }

    /// Direct summary path for tests and callers that already know cwd + id.
    /// Encoding matches `GrokLocalSource.eventsURL` (`/` → `%2F`, …).
    public static func summaryURL(home: URL, cwd: String, sessionID: String) -> URL {
        let events = GrokLocalSource.eventsURL(home: home, cwd: cwd, sessionID: sessionID)
        return events.deletingLastPathComponent().appendingPathComponent("summary.json")
    }

    /// Path-traversal-checked summary URL; rejects session IDs containing `/`,
    /// `\`, `.`, or `..` before building a path.
    public static func validatedSummaryURL(home: URL, cwd: String, sessionID: String) -> URL? {
        guard GrokLocalSource.isSafeSessionID(sessionID) else { return nil }
        return summaryURL(home: home, cwd: cwd, sessionID: sessionID)
    }

    /// Loads `summary.json` via `LocalFileSystem.readSmallFile` and returns a
    /// sanitized label, or `nil` when missing, unreadable, oversized, or out of bounds.
    public static func read(
        summaryURL: URL,
        fileSystem: LocalFileSystem
    ) -> SessionDisplayLabel? {
        guard let data = fileSystem.readSmallFile(summaryURL, maxSummaryBytes) else {
            return nil
        }
        let observedAt = fileSystem.attributes(summaryURL)?.modifiedAt
        return read(data: data, observedAt: observedAt)
    }

    /// Convenience: `sessionDirectory/summary.json`.
    public static func read(
        sessionDirectory: URL,
        fileSystem: LocalFileSystem
    ) -> SessionDisplayLabel? {
        read(summaryURL: summaryURL(sessionDirectory: sessionDirectory), fileSystem: fileSystem)
    }

    /// Pure path for tests and callers that already hold summary bytes.
    public static func read(
        data: Data,
        observedAt: Date? = nil
    ) -> SessionDisplayLabel? {
        guard let decoded = try? JSONDecoder().decode(SummaryTitle.self, from: data),
            let raw = decoded.generatedTitle,
            let text = SessionDisplayLabelSanitizer.sanitize(raw)
        else {
            return nil
        }
        return SessionDisplayLabel(
            text: text,
            source: .grokGeneratedTitle,
            observedAt: observedAt)
    }
}
