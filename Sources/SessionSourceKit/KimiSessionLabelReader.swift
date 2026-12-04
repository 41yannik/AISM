import Foundation

/// Reads Kimi Code's user-set chat titles from `<sessionDir>/state.json`.
///
/// Kimi stores `title` in `state.json`, but when `isCustomTitle` is false the
/// value is the first prompt, auto-copied into the title slot. That is prompt
/// content and must never cross the allowlist, so only a title the user set
/// themselves (`isCustomTitle == true`) is read. Auto-titles resolve to nil
/// and the session shows no chat label.
///
/// `lastPrompt` is never decoded: `StateFile` declares only `title` and
/// `isCustomTitle`, so the decoder skips the prompt fields entirely.
public enum KimiSessionLabelReader {

    /// Matches `KimiCodeLocalSource.maxIndexBytes`.
    public static let maxIndexBytes = 512 * 1024
    /// `state.json` is a few KB on the reference install.
    public static let maxStateBytes = 64 * 1024

    private struct IndexRow: Decodable {
        let sessionId: String
        let sessionDir: String?
    }

    private struct StateFile: Decodable {
        let title: String?
        let isCustomTitle: Bool?
    }

    /// Builds `sessionId → sessionDir` from index bytes. Later lines with the
    /// same id overwrite earlier ones; empty/missing values are skipped.
    public static func index(from data: Data) -> [String: String] {
        var map: [String: String] = [:]
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let row = try? JSONDecoder().decode(IndexRow.self, from: Data(line)),
                !row.sessionId.isEmpty,
                let dir = row.sessionDir,
                !dir.isEmpty
            else { continue }
            map[row.sessionId] = dir
        }
        return map
    }

    /// Loads the index via `readSmallFile`. Empty map when missing or unreadable.
    public static func index(
        from indexURL: URL,
        fileSystem: LocalFileSystem
    ) -> [String: String] {
        guard let data = fileSystem.readSmallFile(indexURL, maxIndexBytes) else {
            return [:]
        }
        return index(from: data)
    }

    /// Exact join on `sessionId`, then read `state.json`; only a user-set
    /// custom title survives. Sanitizer failure → nil.
    public static func label(
        sessionID: String,
        in index: [String: String],
        fileSystem: LocalFileSystem,
        observedAt: Date? = nil
    ) -> SessionDisplayLabel? {
        guard !sessionID.isEmpty,
            let sessionDir = index[sessionID]
        else { return nil }
        let stateURL = URL(fileURLWithPath: sessionDir)
            .appendingPathComponent("state.json")
        guard let data = fileSystem.readSmallFile(stateURL, maxStateBytes),
            let state = try? JSONDecoder().decode(StateFile.self, from: data),
            state.isCustomTitle == true,
            let raw = state.title,
            let text = SessionDisplayLabelSanitizer.sanitize(raw)
        else {
            return nil
        }
        return SessionDisplayLabel(
            text: text,
            source: .kimiCustomTitle,
            observedAt: observedAt ?? fileSystem.attributes(stateURL)?.modifiedAt)
    }
}
