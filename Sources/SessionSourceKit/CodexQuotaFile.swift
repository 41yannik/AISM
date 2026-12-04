import Foundation
import DomainCore

/// The last Codex rate-limit windows the Codex CLI wrote to its own session
/// logs (`~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`), read without a
/// running session. Operator decision 2026-10-01: a signed-in account always
/// shows its limit; before this the overview only knew windows from a live
/// session and said "kein aktueller Wert" the rest of the time.
///
/// Reads the end of recent logs only and keeps numbers only: agent text is
/// never decoded. Every window and plan timestamp comes strictly from the
/// JSON line's own parsed timestamp, never from `now`.
///
/// Many logs carry no windows (`codex exec` runs, "premium" entries), so the
/// scan reads up to `maxFiles` rollouts, newest-modified first, skips those,
/// and keeps the newest sample among the rest. Candidates come from the newest
/// `maxDayFolders` start-date folders, capped per folder at
/// `maxEntriesPerDayFolder`.
public enum CodexQuotaFile {
    /// Maximum tail bytes read per rollout file (256 KiB).
    public static let maxTailBytes = 256 * 1024
    /// Maximum directory entries inspected inside a single day folder.
    public static let maxEntriesPerDayFolder = 256

    /// What one pass over the newest logs found: the newest windows and the
    /// newest reported plan, each with the instant of its own line.
    public struct Report: Sendable {
        public var windows: (windows: [UsageWindow], observedAt: Date)?
        /// Nil plan inside: the newest report named no allowlisted plan.
        public var plan: (plan: CodexPlan?, observedAt: Date)?

        public init(
            windows: (windows: [UsageWindow], observedAt: Date)? = nil,
            plan: (plan: CodexPlan?, observedAt: Date)? = nil
        ) {
            self.windows = windows
            self.plan = plan
        }
    }

    /// Reads each of the newest `maxFiles` log tails once under `<home>/.codex`
    /// and returns both the windows and the plan, so a refresh never scans the
    /// logs twice.
    public static func report(
        home: URL,
        maxFiles: Int = 30,
        maxDayFolders: Int = 14,
        tailBytes: Int = CodexQuotaFile.maxTailBytes,
        now: Date = Date()
    ) -> Report {
        report(
            codexHome: home.appendingPathComponent(".codex", isDirectory: true),
            maxFiles: maxFiles,
            maxDayFolders: maxDayFolders,
            tailBytes: tailBytes,
            now: now)
    }

    /// Reads each of the newest `maxFiles` log tails under `<codexHome>/sessions`.
    public static func report(
        codexHome: URL,
        maxFiles: Int = 30,
        maxDayFolders: Int = 14,
        tailBytes: Int = CodexQuotaFile.maxTailBytes,
        now: Date = Date()
    ) -> Report {
        let root = codexHome.appendingPathComponent("sessions", isDirectory: true)
        let latestAllowed = now.addingTimeInterval(QuotaClock.futureTolerance)
        var report = Report()
        // Every candidate is read: an mtime does not bound the sample time
        // inside the file (clock changes, restored metadata), so the newest
        // sample wins regardless of which file carries it.
        for file in newestRollouts(in: root, dayFolders: maxDayFolders, limit: maxFiles) {
            guard let data = tail(of: file, bytes: tailBytes) else { continue }
            let parsed = foldQuotaLines(data)
            if !parsed.windows.isEmpty, let observedAt = parsed.lastQuotaAt,
                observedAt <= latestAllowed,
                report.windows.map({ observedAt > $0.observedAt }) ?? true
            {
                report.windows = (parsed.windows, observedAt)
            }
            if let observedAt = parsed.codexPlanAt, observedAt <= latestAllowed,
                report.plan.map({ observedAt > $0.observedAt }) ?? true
            {
                report.plan = (parsed.codexPlan, observedAt)
            }
        }
        return report
    }

    /// Rollout files of the newest `dayFolders` date folders (named by
    /// session start), newest modification first, at most `limit`. A
    /// long-running session lives in its start folder but has a fresh mtime,
    /// so the order across folders comes from the mtime, not the folder.
    /// Listing only stats files; nothing is read here.
    /// Only directories named by digits count as year, month or day
    /// folders; anything else in the tree uses no part of the budget.
    static func newestRollouts(in root: URL, dayFolders: Int, limit: Int) -> [URL] {
        let manager = FileManager.default
        func children(_ url: URL) -> [URL] {
            ((try? manager.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
                options: [.skipsHiddenFiles])) ?? [])
        }
        func newestFirst(_ urls: [URL]) -> [URL] {
            urls.filter { url in
                let name = url.lastPathComponent
                return !name.isEmpty && name.allSatisfy { $0.isASCII && $0.isNumber }
                    && (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        }
        var days: [URL] = []
        outer: for year in newestFirst(children(root)) {
            for month in newestFirst(children(year)) {
                for day in newestFirst(children(month)) {
                    if days.count >= dayFolders { break outer }
                    days.append(day)
                }
            }
        }
        var candidates: [(url: URL, modified: Date)] = []
        for day in days {
            // Rollout names start with their timestamp, so a descending name
            // sort keeps the newest when a folder holds more than the cap.
            let entries = children(day)
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
                .prefix(Self.maxEntriesPerDayFolder)
            for entry in entries
            where entry.lastPathComponent.hasPrefix("rollout-") && entry.pathExtension == "jsonl" {
                candidates.append((url: entry, modified: modified(entry)))
            }
        }
        candidates.sort { $0.modified > $1.modified }
        return candidates.prefix(limit).map(\.url)
    }

    private static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate ?? .distantPast
    }

    /// The last `bytes` (capped at `maxTailBytes`) of a regular, non-symlinked
    /// file, opened non-blocking (`O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC`,
    /// `fstat` `S_IFREG`) so a FIFO or symlink cannot hang or escape the tree.
    static func tail(of url: URL, bytes: Int) -> Data? {
        guard bytes > 0, let handle = openRegularFileForReading(url) else { return nil }
        defer { try? handle.close() }
        let cap = min(bytes, Self.maxTailBytes)
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > UInt64(cap) ? size - UInt64(cap) : 0
        guard (try? handle.seek(toOffset: start)) != nil else { return nil }
        var data = Data()
        while data.count < cap {
            let remaining = cap - data.count
            guard let chunk = try? handle.read(upToCount: min(16_384, remaining)), !chunk.isEmpty else {
                break
            }
            data.append(chunk)
        }
        if start > 0, let newline = data.firstIndex(of: 0x0A) {
            data = Data(data[data.index(after: newline)...])
        }
        return data
    }

    // MARK: Strict numbers-only line parser

    private struct LineEnvelope: Decodable {
        let timestamp: String?
        let type: String
        let payload: LinePayload?
    }

    private struct LinePayload: Decodable {
        let type: String?
        let rateLimits: LineRateLimits?

        private enum CodingKeys: String, CodingKey {
            case type
            case rateLimits = "rate_limits"
        }
    }

    private struct LineRateLimits: Decodable {
        let planType: String?
        let primary: LineWindow?
        let secondary: LineWindow?

        private enum CodingKeys: String, CodingKey {
            case primary, secondary
            case planType = "plan_type"
        }
    }

    private struct LineWindow: Decodable {
        let usedPercent: Double?
        let windowMinutes: Int?
        let resetsAt: Int?

        private enum CodingKeys: String, CodingKey {
            case usedPercent = "used_percent"
            case windowMinutes = "window_minutes"
            case resetsAt = "resets_at"
        }
    }

    private struct FoldedQuota {
        var windows: [UsageWindow] = []
        var lastQuotaAt: Date?
        var codexPlan: CodexPlan?
        var codexPlanAt: Date?
    }

    /// Parses only `timestamp`, `type`, `payload.type`, and `payload.rate_limits`
    /// from complete JSONL lines. Every window and plan timestamp comes strictly
    /// from the line's own parsed `timestamp` (never falling back to `now`), so
    /// an unstamped line cannot masquerade as newer than a fresh sign-in.
    private static func foldQuotaLines(_ data: Data) -> FoldedQuota {
        var result = FoldedQuota()
        guard !data.isEmpty else { return result }
        var lineStart = data.startIndex
        while lineStart < data.endIndex {
            guard let lineEnd = data[lineStart...].firstIndex(of: 0x0A) else { break }
            let line = data[lineStart..<lineEnd]
            lineStart = data.index(after: lineEnd)
            guard !line.isEmpty,
                let envelope = try? JSONDecoder().decode(LineEnvelope.self, from: Data(line)),
                envelope.type == "event_msg",
                let payload = envelope.payload,
                payload.type == "token_count",
                let rateLimits = payload.rateLimits,
                let eventAt = TranscriptTail.timestamp(envelope.timestamp)
            else { continue }

            if rateLimits.planType?.isEmpty == false {
                result.codexPlan = CodexPlan(planType: rateLimits.planType)
                result.codexPlanAt = eventAt
            }
            // The windows of ONE line only. Merging an older line's window
            // with a newer line's time would give it fake freshness, for
            // example a primary window from before a sign-in carried past it
            // by a later secondary-only line.
            var lineWindows: [UsageWindow] = []
            for info in [rateLimits.primary, rateLimits.secondary].compactMap({ $0 }) {
                guard let percent = info.usedPercent,
                    let minutes = info.windowMinutes,
                    let window = UsageWindow(
                        validatedPercent: percent,
                        windowMinutes: minutes,
                        resetsAtEpochSeconds: info.resetsAt)
                else { continue }
                lineWindows.removeAll { $0.windowMinutes == window.windowMinutes }
                lineWindows.append(window)
            }
            guard !lineWindows.isEmpty else { continue }
            lineWindows.sort { $0.windowMinutes < $1.windowMinutes }
            result.windows = Array(lineWindows.prefix(UsageLedger.maxWindowsPerSession))
            result.lastQuotaAt = eventAt
        }
        return result
    }
}
