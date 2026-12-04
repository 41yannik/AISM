import DomainCore
import Foundation
import SQLite3

/// Reads OpenCode-family local SQLite session databases (`opencode.db` and
/// `mimocode.db`) using read-only parameterized queries.
///
/// Selects only structural columns from `session` (`id`, `directory`,
/// `parent_id`, `time_created`, `time_updated`, `time_archived`) and numeric
/// token sums from `message` via `json_extract`. Prompt text, answer text, and
/// chat history never leave SQLite.
public struct OpenCodeLocalSource: LocalSessionSource, UsageReportingSource {

    public let member: OpenCodeFamilyMember
    public var providerID: String { member.providerID }
    public var verification: SourceVerification { .pathsVerifiedOnly }

    static let maxSessions = 64
    public static let defaultLivenessWindow: TimeInterval = 15 * 60
    static let subagentClockSkewTolerance: TimeInterval = 2
    static let maxModelKeyLength = 128
    static let unknownModelKey = "unknown"

    private static let transientDestructor = unsafeBitCast(
        OpaquePointer(bitPattern: -1), to: sqlite3_destructor_type.self)

    private let home: URL
    private let livenessWindow: TimeInterval

    public init(
        member: OpenCodeFamilyMember = AIProviderCatalog.openCodeFamily[0],
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        livenessWindow: TimeInterval = OpenCodeLocalSource.defaultLivenessWindow
    ) {
        self.member = member
        self.home = home
        self.livenessWindow = livenessWindow
    }

    public var databaseURL: URL {
        OpenCodeSessionLabelReader.databaseURL(home: home, member: member)
    }

    private struct SessionRow {
        let id: String
        let directory: String?
        let parentID: String?
        let createdAt: Date?
        let updatedAt: Date
    }

    public func scan(now: Date, previous: KnownFileFacts = [:]) -> ScanResult {
        guard let db = openReadOnlyDatabase() else {
            return ScanResult(sessions: [], rosterReadable: false)
        }
        defer { sqlite3_close(db) }

        guard let rows = queryActiveSessions(db: db, limit: Self.maxSessions * 2, now: now) else {
            return ScanResult(sessions: [], rosterReadable: false)
        }

        var diagnostics = SourceDiagnostics(rosterEntries: rows.count)
        var excluded = Set<SessionKey>()
        var parentBackgroundAt: [String: Date] = [:]
        let horizon = now.addingTimeInterval(Self.subagentClockSkewTolerance)

        for row in rows {
            guard let parentID = row.parentID, !parentID.isEmpty else { continue }
            excluded.insert(SessionKey(provider: providerID, providerSessionID: row.id))
            diagnostics.subagentsExcluded += 1
            if row.updatedAt <= horizon {
                let current = parentBackgroundAt[parentID]
                if current.map({ row.updatedAt > $0 }) ?? true {
                    parentBackgroundAt[parentID] = row.updatedAt
                }
            }
        }

        var sessions: [ObservedSession] = []
        for row in rows {
            if sessions.count >= Self.maxSessions { break }
            if let parentID = row.parentID, !parentID.isEmpty { continue }
            let key = SessionKey(provider: providerID, providerSessionID: row.id)
            let backgroundAt = parentBackgroundAt[row.id]
            let latestTouch = max(row.updatedAt, backgroundAt ?? .distantPast)
            guard now.timeIntervalSince(latestTouch) <= livenessWindow else { continue }

            let cwd = Self.validatedAbsolutePath(row.directory)
            sessions.append(
                ObservedSession(
                    key: key,
                    pid: nil,
                    processStartTimeMicros: nil,
                    cwd: cwd,
                    workspaceRoot: cwd,
                    startedAt: row.createdAt,
                    phase: .indeterminate,
                    phaseAt: min(row.updatedAt, now),
                    transcriptAdvancedAt: min(row.updatedAt, now),
                    transcriptSize: nil,
                    basis: .rosterOnly,
                    backgroundActivityAt: backgroundAt))
        }

        return ScanResult(
            sessions: sessions,
            excludedSessions: excluded,
            rosterReadable: true,
            diagnostics: diagnostics)
    }

    public func scanUsage(now: Date, previous: UsageLedger) -> UsageScanResult {
        guard let db = openReadOnlyDatabase() else {
            return UsageScanResult(sourceReadable: false)
        }
        defer { sqlite3_close(db) }

        guard let rows = queryActiveSessions(db: db, limit: Self.maxSessions * 2, now: now) else {
            return UsageScanResult(sourceReadable: false)
        }

        let sql = """
            SELECT
                COALESCE(
                    NULLIF(json_extract(data, '$.modelID'), ''),
                    NULLIF(json_extract(data, '$.model.modelID'), ''),
                    'unknown'
                ),
                SUM(COALESCE(CAST(json_extract(data, '$.tokens.input') AS INTEGER), 0)),
                SUM(COALESCE(CAST(json_extract(data, '$.tokens.output') AS INTEGER), 0)),
                SUM(COALESCE(CAST(json_extract(data, '$.tokens.cache.read') AS INTEGER), 0)),
                SUM(COALESCE(CAST(json_extract(data, '$.tokens.cache.write') AS INTEGER), 0)),
                MAX(time_updated)
            FROM message
            WHERE session_id = ?
              AND json_extract(data, '$.role') = 'assistant'
            GROUP BY 1
            LIMIT ?
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
            let statement
        else {
            // Database exists with `session` table, but no `message` table yet.
            return UsageScanResult(samples: [:], accumulators: [:], sourceReadable: true)
        }
        defer { sqlite3_finalize(statement) }

        var samples: [String: SessionUsageSample] = [:]
        var visited = 0
        for row in rows {
            if visited >= Self.maxSessions { break }
            if let parentID = row.parentID, !parentID.isEmpty { continue }
            guard now.timeIntervalSince(row.updatedAt) <= livenessWindow else { continue }
            visited += 1

            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            let boundSession = row.id.withCString { pointer in
                sqlite3_bind_text(statement, 1, pointer, -1, Self.transientDestructor)
            }
            let boundLimit = sqlite3_bind_int(
                statement, 2, Int32(UsageLedger.maxModelsPerSession + 1))
            guard boundSession == SQLITE_OK, boundLimit == SQLITE_OK else { continue }

            var totalsByModel: [String: UsageTokenTotals] = [:]
            var incomplete = false
            var latestUsageAt: Date?

            while sqlite3_step(statement) == SQLITE_ROW {
                let rawModel = Self.textColumn(statement, column: 0) ?? Self.unknownModelKey
                let safeModel =
                    rawModel.count <= Self.maxModelKeyLength ? rawModel : Self.unknownModelKey
                let input = Self.nonNegativeIntColumn(statement, column: 1)
                let output = Self.nonNegativeIntColumn(statement, column: 2)
                let cacheRead = Self.nonNegativeIntColumn(statement, column: 3)
                let cacheWrite = Self.nonNegativeIntColumn(statement, column: 4)
                let totals = UsageTokenTotals(
                    inputTokens: input,
                    outputTokens: output,
                    cacheReadTokens: cacheRead,
                    cacheWriteTokens: cacheWrite)
                guard !totals.isEmpty, totals.isPlausible else { continue }

                if totalsByModel[safeModel] == nil,
                    totalsByModel.count >= UsageLedger.maxModelsPerSession
                {
                    incomplete = true
                    continue
                }
                totalsByModel[safeModel] = (totalsByModel[safeModel] ?? UsageTokenTotals()) + totals
                if let stamp = Self.epochMillisecondsColumn(statement, column: 5, now: now) {
                    if latestUsageAt.map({ stamp > $0 }) ?? true {
                        latestUsageAt = stamp
                    }
                }
            }

            guard !totalsByModel.isEmpty else { continue }
            let key = SessionKey(provider: providerID, providerSessionID: row.id)
            samples[key.storageKey] = SessionUsageSample(
                totalsByModel: totalsByModel,
                scope: .providerSessionTotal,
                totalsIncomplete: incomplete,
                observedAt: min(latestUsageAt ?? row.updatedAt, now))
        }

        return UsageScanResult(samples: samples, accumulators: [:], sourceReadable: true)
    }

    // MARK: SQLite helpers

    private func openReadOnlyDatabase() -> OpaquePointer? {
        let path = databaseURL.path
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return nil }
        var db: OpaquePointer?
        guard
            sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
                == SQLITE_OK,
            let db
        else {
            sqlite3_close(db)
            return nil
        }
        sqlite3_busy_timeout(db, 250)
        return db
    }

    private func queryActiveSessions(
        db: OpaquePointer, limit: Int, now: Date
    ) -> [SessionRow]? {
        let sql = """
            SELECT id, directory, parent_id, time_created, time_updated, time_archived
            FROM session
            WHERE time_archived IS NULL
            ORDER BY time_updated DESC
            LIMIT ?
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
            let statement
        else { return nil }
        defer { sqlite3_finalize(statement) }

        guard sqlite3_bind_int(statement, 1, Int32(limit)) == SQLITE_OK else { return nil }

        var rows: [SessionRow] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            // BUSY, CORRUPT or IOERR is not an empty roster: a partial result
            // must not read as "these are all the sessions".
            guard step == SQLITE_ROW else { return nil }
            guard let id = Self.textColumn(statement, column: 0),
                GrokLocalSource.isSafeSessionID(id),
                let updatedAt = Self.epochMillisecondsColumn(statement, column: 4, now: now)
            else { continue }
            let directory = Self.textColumn(statement, column: 1)
            let parentID = Self.textColumn(statement, column: 2)
            let createdAt = Self.epochMillisecondsColumn(statement, column: 3, now: now)
            rows.append(
                SessionRow(
                    id: id,
                    directory: directory,
                    parentID: parentID,
                    createdAt: createdAt,
                    updatedAt: updatedAt))
        }
        return rows
    }

    private static func validatedAbsolutePath(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
            trimmed.hasPrefix("/"), trimmed != "/"
        else { return nil }
        return trimmed
    }

    private static func textColumn(_ statement: OpaquePointer?, column: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, column) else { return nil }
        return String(cString: pointer)
    }

    private static func nonNegativeIntColumn(_ statement: OpaquePointer?, column: Int32) -> Int {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL else { return 0 }
        let raw = sqlite3_column_int64(statement, column)
        guard raw > 0 else { return 0 }
        return raw > Int64(Int.max) ? Int.max : Int(raw)
    }

    private static func epochMillisecondsColumn(
        _ statement: OpaquePointer?, column: Int32, now: Date
    ) -> Date? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL else { return nil }
        let raw = sqlite3_column_double(statement, column)
        guard raw.isFinite, raw >= 1_000_000_000_000, raw < 10_000_000_000_000 else {
            return nil
        }
        let date = Date(timeIntervalSince1970: raw / 1_000)
        // A stamp beyond the honest clock tolerance is not evidence: dropping
        // it keeps a bogus future `time_updated` from holding a closed session
        // inside the liveness window.
        guard date <= now.addingTimeInterval(QuotaClock.futureTolerance) else { return nil }
        return min(date, now)
    }
}
