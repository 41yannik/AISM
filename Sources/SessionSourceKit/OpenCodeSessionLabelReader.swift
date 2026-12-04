import DomainCore
import Foundation
import SQLite3

/// Reads the allowlisted OpenCode chat title from the local SQLite database.
///
/// Source of truth: the `session.title` column in
/// `~/.local/share/opencode/opencode.db` (observed on OpenCode 1.18.x, where
/// session state moved from JSON storage into SQLite). The column is a
/// dedicated client-maintained title field — the same trust class as Grok's
/// `generated_title` — and is the only column this reader selects besides
/// `time_updated` for the observation stamp.
///
/// Privacy and robustness rules:
/// - The database opens read-only against the live file. Any open, prepare,
///   bind, or step failure returns `nil`; the UI falls back to "no title"
///   instead of guessing.
/// - Message, part, and history tables are never queried. The statement is a
///   single indexed primary-key lookup bounded with `LIMIT 1`.
/// - The title passes through `SessionDisplayLabelSanitizer` before it can
///   become a display label, so oversized or control-bearing values are
///   dropped entirely.
public enum OpenCodeSessionLabelReader {

    /// The Swift SDK module does not expose `SQLITE_TRANSIENT`. The explicit
    /// destructor bit pattern makes SQLite copy the bound text, so the caller
    /// string never needs to outlive the bind call.
    private static let transientDestructor = unsafeBitCast(
        OpaquePointer(bitPattern: -1), to: sqlite3_destructor_type.self)

    /// Database location for an OpenCode-family client:
    /// `<home>/.local/share/opencode/opencode.db` by default, or
    /// `<home>/.local/share/mimocode/mimocode.db` for MiMo Code, whose
    /// `session` table carries the same `id`, `title` and `time_updated`
    /// columns (checked on MiMo Code 0.1.15, 2026-10-01).
    public static func databaseURL(
        home: URL, member: OpenCodeFamilyMember = AIProviderCatalog.openCodeFamily[0]
    ) -> URL {
        home.appendingPathComponent(member.databasePath)
    }

    /// Opens the database read-only and resolves one session title.
    public static func read(databaseURL: URL, sessionID: String) -> SessionDisplayLabel? {
        let path = databaseURL.path
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
            return nil
        }
        var db: OpaquePointer?
        guard
            sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
                == SQLITE_OK, let db
        else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }

        let sql = "SELECT title, time_updated FROM session WHERE id = ? LIMIT 1"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
            let statement
        else {
            return nil
        }
        defer { sqlite3_finalize(statement) }

        let bound = sessionID.withCString { pointer in
            sqlite3_bind_text(statement, 1, pointer, -1, transientDestructor)
        }
        guard bound == SQLITE_OK else { return nil }
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }

        guard let rawTitle = textColumn(statement, column: 0) else { return nil }
        guard let text = SessionDisplayLabelSanitizer.sanitize(rawTitle) else { return nil }
        let observedAt = millisecondsColumn(statement, column: 1)
            .map { Date(timeIntervalSince1970: $0 / 1_000) }
        return SessionDisplayLabel(
            text: text,
            source: .opencodeSessionTitle,
            observedAt: observedAt)
    }

    private static func textColumn(_ statement: OpaquePointer?, column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: pointer)
    }

    private static func millisecondsColumn(
        _ statement: OpaquePointer?, column: Int32
    ) -> Double? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(statement, column)
    }
}
