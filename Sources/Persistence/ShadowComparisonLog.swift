import Foundation
import DomainCore

/// Bounded structural-only shadow record. It contains no provider/session ID,
/// path, event payload or sensor value.
public struct ShadowComparisonRecord: Codable, Equatable, Sendable {
    public var at: Date
    public var comparedSessions: Int
    public var activityDifferences: Int
    public var confidenceDifferences: Int
    public var lifecycleDifferences: Int
    public var conflictDifferences: Int

    /// False marks a clean day: the two projections agreed on everything the
    /// rollout gate cares about.
    public var hasDifference: Bool {
        activityDifferences > 0 || confidenceDifferences > 0
            || lifecycleDifferences > 0 || conflictDifferences > 0
    }

    /// The gate deliberately ignores confidence: the V3 heartbeat fix makes the
    /// two projections disagree there by design during long turns, and that
    /// divergence is intended, not a rollout risk.
    public var blocksRollout: Bool {
        activityDifferences > 0 || lifecycleDifferences > 0 || conflictDifferences > 0
    }

    public init(at: Date, diagnostics: ShadowFusionDiagnostics) {
        self.at = at
        self.comparedSessions = diagnostics.comparedSessions
        self.activityDifferences = diagnostics.activityDifferences
        self.confidenceDifferences = diagnostics.confidenceDifferences
        self.lifecycleDifferences = diagnostics.lifecycleDifferences
        self.conflictDifferences = diagnostics.conflictDifferences
    }
}

/// What the shadow log says about activating the fusion mode.
public struct ShadowRolloutSummary: Codable, Equatable, Sendable {
    public static let requiredConflictFreeDays = 7

    public var records: Int
    /// Consecutive calendar days, counting back from today, that were observed
    /// and produced no activity, lifecycle or conflict difference.
    public var conflictFreeDays: Int
    public var lastDifferenceAt: Date?
    public var activityDifferences: Int
    public var lifecycleDifferences: Int
    public var conflictDifferences: Int
    /// Reported separately: after the V3 heartbeat fix the two projections are
    /// EXPECTED to differ here, so this must not block the rollout.
    public var confidenceDifferences: Int

    public var meetsRequirement: Bool {
        conflictFreeDays >= Self.requiredConflictFreeDays
    }

    public init(records: [ShadowComparisonRecord], now: Date) {
        self.records = records.count
        self.activityDifferences = records.reduce(0) { $0 + $1.activityDifferences }
        self.lifecycleDifferences = records.reduce(0) { $0 + $1.lifecycleDifferences }
        self.conflictDifferences = records.reduce(0) { $0 + $1.conflictDifferences }
        self.confidenceDifferences = records.reduce(0) { $0 + $1.confidenceDifferences }
        self.lastDifferenceAt = records.filter(\.hasDifference).map(\.at).max()

        let calendar = Calendar(identifier: .gregorian)
        var byDay: [Date: Bool] = [:]
        for record in records {
            let day = calendar.startOfDay(for: record.at)
            byDay[day] = (byDay[day] ?? false) || record.blocksRollout
        }
        var streak = 0
        var cursor = calendar.startOfDay(for: now)
        // A day with no record at all breaks the streak: unobserved is not
        // clean. Today is allowed to be missing, since it may not be over.
        while let blocked = byDay[cursor] {
            if blocked { break }
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else {
                break
            }
            cursor = previous
        }
        self.conflictFreeDays = streak
    }
}

public struct ShadowComparisonLog: Sendable {
    public static let maxRecords = 100
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func read() -> [ShadowComparisonRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ShadowComparisonRecord].self, from: data)) ?? []
    }

    /// A day that produced no difference has to leave a trace too. Without it
    /// an empty log is indistinguishable from "the app never ran", and the
    /// release criterion "seven conflict-free shadow days" is unmeasurable.
    private static func isSameDay(_ lhs: Date, _ rhs: Date) -> Bool {
        Calendar(identifier: .gregorian).isDate(lhs, inSameDayAs: rhs)
    }

    @discardableResult
    public func append(
        _ diagnostics: ShadowFusionDiagnostics,
        at: Date = Date()
    ) -> Bool {
        let hasDifference =
            diagnostics.activityDifferences > 0
            || diagnostics.confidenceDifferences > 0
            || diagnostics.lifecycleDifferences > 0
            || diagnostics.conflictDifferences > 0
        // Nothing compared means nothing observed; that is not a clean day.
        guard hasDifference || diagnostics.comparedSessions > 0 else { return true }
        var records = read()
        let next = ShadowComparisonRecord(at: at, diagnostics: diagnostics)
        if !hasDifference {
            // At most one clean marker per calendar day, refreshed in place.
            if let last = records.last, Self.isSameDay(last.at, at),
                last.hasDifference
            {
                return true
            }
            if let last = records.last, Self.isSameDay(last.at, at) {
                records.removeLast()
            }
            records.append(next)
            return persist(records)
        }
        // Deduplicate only WITHIN a day. Across days an identical reading is
        // new information: it says the day was observed, and a day without a
        // record cannot be judged clean.
        if let previous = records.last,
            Self.isSameDay(previous.at, at),
            previous.comparedSessions == next.comparedSessions,
            previous.activityDifferences == next.activityDifferences,
            previous.confidenceDifferences == next.confidenceDifferences,
            previous.lifecycleDifferences == next.lifecycleDifferences,
            previous.conflictDifferences == next.conflictDifferences
        {
            return true
        }
        records.append(next)
        return persist(records)
    }

    /// Rollout readiness derived from the log alone, so the release gate stops
    /// being a hard-coded zero.
    public func summary(now: Date = Date()) -> ShadowRolloutSummary {
        ShadowRolloutSummary(records: read(), now: now)
    }

    private func persist(_ input: [ShadowComparisonRecord]) -> Bool {
        var records = input
        records = Array(records.suffix(Self.maxRecords))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(records) else { return false }
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        guard (try? data.write(to: url, options: .atomic)) != nil else { return false }
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: url.path)
        return true
    }
}
