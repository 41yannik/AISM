import Foundation

/// Reads allowlisted Codex thread labels from `session_index.jsonl`.
///
/// Source of truth: `~/.codex/session_index.jsonl` rows with `id` and
/// `thread_name`. Join is **exact** on `providerSessionID == id` only — no
/// fuzzy UUID matching against rollout paths. Rollout bodies are never opened
/// for titles.
///
/// Typical use per scan tick: load the index once into an in-memory map, then
/// look up each visible Codex `providerSessionID`.
public enum CodexSessionLabelReader {

    /// Bound for the whole index file (measured ~12 KB on reference install).
    public static let maxIndexBytes = 256 * 1024

    /// Only the join + title keys. Unknown JSON keys are ignored by the decoder.
    private struct IndexRow: Decodable {
        let id: String
        let threadName: String?

        enum CodingKeys: String, CodingKey {
            case id
            case threadName = "thread_name"
        }
    }

    /// Builds `id → thread_name` from index bytes. Later lines with the same
    /// `id` overwrite earlier ones. Empty / missing `id` or `thread_name` are
    /// skipped. Values are stored raw; sanitizer runs at lookup.
    ///
    /// The index is a small registry read as a whole (`readSmallFile`); every
    /// non-empty line is attempted. Unlike transcript tails, there is no
    /// mid-file window, so incomplete trailing fragments are rare — invalid
    /// JSON lines are simply skipped.
    public static func index(from data: Data) -> [String: String] {
        var map: [String: String] = [:]
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let row = try? JSONDecoder().decode(IndexRow.self, from: Data(line)),
                !row.id.isEmpty,
                let name = row.threadName,
                !name.isEmpty
            else {
                continue
            }
            map[row.id] = name
        }
        return map
    }

    /// Loads the index via `readSmallFile`. Returns an empty map when missing,
    /// unreadable, or larger than `maxIndexBytes`.
    public static func index(
        from indexURL: URL,
        fileSystem: LocalFileSystem
    ) -> [String: String] {
        guard let data = fileSystem.readSmallFile(indexURL, maxIndexBytes) else {
            return [:]
        }
        return index(from: data)
    }

    /// Exact join: `sessionID` must equal an index `id`. Sanitizer failure → nil.
    public static func label(
        sessionID: String,
        in index: [String: String],
        observedAt: Date? = nil
    ) -> SessionDisplayLabel? {
        guard !sessionID.isEmpty,
            let raw = index[sessionID],
            let text = SessionDisplayLabelSanitizer.sanitize(raw)
        else {
            return nil
        }
        return SessionDisplayLabel(
            text: text,
            source: .codexThreadName,
            observedAt: observedAt)
    }

    /// Load index from URL and resolve one session id (exact join).
    public static func read(
        sessionID: String,
        indexURL: URL,
        fileSystem: LocalFileSystem
    ) -> SessionDisplayLabel? {
        let map = index(from: indexURL, fileSystem: fileSystem)
        let observedAt = fileSystem.attributes(indexURL)?.modifiedAt
        return label(sessionID: sessionID, in: map, observedAt: observedAt)
    }
}
