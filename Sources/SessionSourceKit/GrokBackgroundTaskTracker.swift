import Foundation
import DomainCore

/// Incremental reader of Grok's `updates.jsonl`: ONE pass folds the
/// `background_tasks` snapshots (ADR-022, plan G1), the newest `turn_completed`
/// usage totals and the newest `retry_state` (ADR-021 addendum).
///
/// The newest snapshot sits hundreds of lines and up to megabytes before the
/// end of the file (measured), so a fixed tail window misses it. Per session
/// the tracker keeps a byte offset and the newest snapshot state, and each
/// scan reads only the bytes appended since, up to a cap.
///
/// Retained from a line (the whole marker line is parsed transiently, but only
/// these values are kept): `timestamp`, `method`, `params.update.sessionUpdate`,
/// `params.update.tasks[].status` and `.started_at`, the numeric
/// `params.update.usage` fields (token counters, `costUsdTicks`, the KEYS of
/// `modelUsage` as opaque identifiers) and the `retry_state` type, attempt
/// flag and `is_rate_limited`. A line is parsed only when it contains one of
/// the marker texts, and only these values are retained; `reason`, commands, paths
/// and every other string never survive the parse. State holds flags, numbers
/// and dates.
final class GrokBackgroundTaskTracker: @unchecked Sendable {

    enum Snapshot: Equatable {
        /// The newest snapshot was present but not readable.
        case garbled
        /// `startedAt` is nil for a running task whose start time is missing
        /// or unreadable; such a task cannot be corroborated.
        case tasks(running: [Date?])
    }

    /// The newest `turn_completed` usage. Totals are SESSION totals (they
    /// include history Grok inherited on resume), so only the newest one
    /// counts and nothing is ever summed.
    enum Usage: Equatable {
        case garbled
        case reported(UsageSnapshot)
    }

    struct UsageSnapshot: Equatable {
        var totalsByModel: [String: UsageTokenTotals]
        /// A model-cap drop truncated the per-model map: no cost.
        var totalsIncomplete: Bool
        /// `costUsdTicks / 1e10`, only when finite, not negative and complete.
        var costUSD: Double?
        var at: Date?
    }

    /// The newest `retry_state`, cleared by any later `turn_completed`.
    enum Retry: Equatable {
        case garbled
        case retrying
        /// `failed` or `exhausted` with `is_rate_limited == true`; `at` is the
        /// line's own timestamp (nil: unreadable, so no row).
        case rateLimited(at: Date?)
        /// `failed` or `exhausted` without the rate-limit flag.
        case failedOther
    }

    struct View: Equatable {
        var background: Snapshot?
        var usage: Usage?
        var retry: Retry?
    }

    /// Cost ticks per US dollar (documented in Grok's sessions guide).
    static let costTicksPerUSD = 10_000_000_000.0

    /// Where a first contact starts: this far before the current end of the
    /// file. A snapshot older than this is no evidence.
    static let initialWindowBytes: UInt64 = 16 * 1024 * 1024
    static let defaultReadBytesPerScan = 1024 * 1024
    private static let headBytes = 4_096
    private static let backgroundMarker = Data("\"background_tasks\"".utf8)
    private static let usageMarker = Data("\"turn_completed\"".utf8)
    private static let retryMarker = Data("\"retry_state\"".utf8)
    private static let method = "_x.ai/session/update"

    private struct State {
        var offset: UInt64
        var size: Int64
        var modifiedAt: Date
        var head: Int?
        var latest: Snapshot?
        var usage: Usage?
        var retry: Retry?
        var caughtUp: Bool
        /// The first read of a mid-file start begins inside a line.
        var skipPartialLine: Bool
    }

    private let lock = NSLock()
    private var states: [String: State] = [:]
    private let readBytesPerScan: Int

    init(readBytesPerScan: Int = GrokBackgroundTaskTracker.defaultReadBytesPerScan) {
        self.readBytesPerScan = readBytesPerScan
    }

    /// The newest background snapshot, or nil for "no evidence": file missing,
    /// still catching up, or no snapshot seen.
    func snapshot(
        sessionKey: String, updates: URL, fileSystem: LocalFileSystem, now: Date? = nil
    ) -> Snapshot? {
        view(sessionKey: sessionKey, updates: updates, fileSystem: fileSystem, now: now)?.background
    }

    /// Everything the one pass knows, or nil for "no evidence": file missing
    /// or still catching up. Fields are nil individually when their kind was
    /// not seen.
    func view(
        sessionKey: String, updates: URL, fileSystem: LocalFileSystem, now: Date? = nil
    ) -> View? {
        lock.lock(); defer { lock.unlock() }
        guard let facts = fileSystem.attributes(updates) else {
            states[sessionKey] = nil
            return nil
        }
        let head = fileSystem.readFirstLine(updates, Self.headBytes)?.hashValue
        var state = states[sessionKey]
        if let existing = state {
            let shrunk = facts.size < Int64(existing.offset)
            let replaced = existing.head != nil && head != existing.head
            if shrunk || replaced { state = nil }
        }
        var current =
            state
            ?? {
                let size = UInt64(max(facts.size, 0))
                let start = size > Self.initialWindowBytes ? size - Self.initialWindowBytes : 0
                return State(
                    offset: start, size: facts.size, modifiedAt: facts.modifiedAt,
                    head: head, latest: nil, usage: nil, retry: nil, caughtUp: false,
                    skipPartialLine: start > 0)
            }()
        current.head = current.head ?? head

        let unchanged =
            state != nil && current.caughtUp
            && current.size == facts.size && current.modifiedAt == facts.modifiedAt
        if !unchanged {
            read(&current, updates: updates, fileSystem: fileSystem, size: facts.size, now: now)
            current.size = facts.size
            current.modifiedAt = facts.modifiedAt
        }
        states[sessionKey] = current
        return current.caughtUp
            ? View(background: current.latest, usage: current.usage, retry: current.retry)
            : nil
    }

    func prune(keeping keys: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        states = states.filter { keys.contains($0.key) }
    }

    private func read(
        _ state: inout State, updates: URL, fileSystem: LocalFileSystem, size: Int64, now: Date?
    ) {
        guard let read = fileSystem.readAppended(updates, state.offset, readBytesPerScan) else {
            state.caughtUp = false
            return
        }
        var chunk = read.data
        var advanced = chunk.count
        if state.skipPartialLine {
            if let newline = chunk.firstIndex(of: 0x0A) {
                chunk = chunk.suffix(from: chunk.index(after: newline))
                state.skipPartialLine = false
            } else {
                // No line start inside the window yet: skip it whole.
                state.offset += UInt64(advanced)
                state.caughtUp = false
                return
            }
        }
        let atCap = read.data.count >= readBytesPerScan
        // Only complete lines are consumed; a trailing partial line waits.
        if let lastNewline = chunk.lastIndex(of: 0x0A) {
            let complete = chunk.prefix(through: lastNewline)
            fold(complete, into: &state, now: now)
            advanced = read.data.count - (chunk.count - complete.count)
        } else if atCap {
            // A full-cap chunk with no newline is an oversize record: skip it.
            // Its remainder starts mid-line, so the next read must resync on
            // a line start instead of parsing a fragment.
            state.skipPartialLine = true
        } else {
            advanced = read.data.count - chunk.count
        }
        state.offset += UInt64(advanced)
        state.caughtUp = !atCap
    }

    private func fold(_ lines: Data, into state: inout State, now: Date?) {
        for line in lines.split(separator: 0x0A) {
            let hasBackground = line.range(of: Self.backgroundMarker) != nil
            let hasUsage = line.range(of: Self.usageMarker) != nil
            let hasRetry = line.range(of: Self.retryMarker) != nil
            guard hasBackground || hasUsage || hasRetry else { continue }
            // A complete marker line that cannot be read, or that claims the
            // method but not the shape, is the newest word of unknown meaning
            // for the kinds it mentions: no evidence, and an older value must
            // not stand in for it.
            func garble() {
                if hasBackground { state.latest = .garbled }
                if hasUsage { state.usage = .garbled; state.retry = nil }
                if hasRetry { state.retry = .garbled }
            }
            guard
                let object = try? JSONSerialization.jsonObject(with: Data(line))
                    as? [String: Any]
            else {
                garble()
                continue
            }
            guard object["method"] as? String == Self.method else { continue }
            guard let params = object["params"] as? [String: Any],
                let update = params["update"] as? [String: Any],
                let kind = update["sessionUpdate"] as? String
            else {
                garble()
                continue
            }
            switch kind {
            case "background_tasks":
                state.latest = Self.snapshot(from: update)
            case "turn_completed":
                // A later turn ends any rate-limit state before it.
                state.retry = nil
                let nextUsage = Self.usage(from: update, line: object, now: now)
                // Never prefer an unstamped usage line over a stamped one (P2.9).
                if case .reported(let existing) = state.usage, existing.at != nil,
                    case .reported(let incoming) = nextUsage, incoming.at == nil
                {
                    continue
                }
                state.usage = nextUsage
            case "retry_state":
                // Measured shape: the fields sit directly in `params.update`.
                state.retry = Self.retry(from: update, line: object, now: now)
            default:
                // Another update kind that merely mentions a marker text.
                continue
            }
        }
    }

    // MARK: Numbers

    /// A JSON number that is a whole, non-negative integer. Booleans and
    /// strings are not numbers.
    private static func count(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        let double = number.doubleValue
        // Above the plausibility cap a counter is corrupt or hostile, not a
        // large session: the snapshot carrying it is garbled (no evidence),
        // so no sum downstream can overflow.
        guard double.isFinite, double >= 0, double == double.rounded(),
            double <= Double(UsageTokenTotals.plausibleCounterMaximum)
        else { return nil }
        return Int(double)
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        return number.doubleValue
    }

    private static func totals(from usage: [String: Any]) -> UsageTokenTotals? {
        guard let input = count(usage["inputTokens"]),
            let output = count(usage["outputTokens"])
        else { return nil }
        // Cache counters are optional, but when present they must be numbers.
        var cacheRead = 0
        var cacheWrite = 0
        if let raw = usage["cachedReadTokens"] {
            guard let value = count(raw) else { return nil }
            cacheRead = value
        }
        if let raw = usage["cacheCreationTokens"] {
            guard let value = count(raw) else { return nil }
            cacheWrite = value
        }
        return UsageTokenTotals(
            inputTokens: input, outputTokens: output,
            cacheReadTokens: cacheRead, cacheWriteTokens: cacheWrite)
    }

    static let unknownModelKey = "unknown"
    static let maxModelKeyLength = 128

    private static func usage(
        from update: [String: Any], line: [String: Any], now: Date?
    ) -> Usage {
        guard let usage = update["usage"] as? [String: Any],
            let top = totals(from: usage)
        else { return .garbled }
        var byModel: [String: UsageTokenTotals] = [:]
        var incomplete = false
        if let models = usage["modelUsage"] as? [String: Any], !models.isEmpty {
            // Keys are opaque identifiers. A per-model entry that does not
            // read cleanly drops only the attribution, not the totals: the
            // session total above is the truth.
            var parsed: [String: UsageTokenTotals] = [:]
            for (key, value) in models {
                guard let entry = value as? [String: Any],
                    let entryTotals = totals(from: entry)
                else { parsed = [:]; break }
                // A key is an opaque identifier, but not an unbounded one: an
                // overlong key attributes to the unknown bucket instead.
                let safeKey = key.count <= maxModelKeyLength ? key : unknownModelKey
                parsed[safeKey] = (parsed[safeKey] ?? UsageTokenTotals()) + entryTotals
            }
            if parsed.isEmpty {
                byModel = [unknownModelKey: top]
            } else if parsed.count > UsageLedger.maxModelsPerSession {
                for key in parsed.keys.sorted().prefix(UsageLedger.maxModelsPerSession) {
                    byModel[key] = parsed[key]
                }
                incomplete = true
            } else {
                byModel = parsed
            }
        } else {
            byModel = [unknownModelKey: top]
        }
        var cost: Double?
        if !incomplete, let ticks = number(usage["costUsdTicks"]) {
            let usd = ticks / costTicksPerUSD
            if usd.isFinite, usd >= 0 { cost = usd }
        }
        let parsedStamp = parseTimestamp(of: line, now: now)
        if case .future = parsedStamp {
            return .garbled
        }
        let stamp: Date? = {
            if case .valid(let date) = parsedStamp { return date }
            return nil
        }()
        return .reported(
            UsageSnapshot(
                totalsByModel: byModel, totalsIncomplete: incomplete, costUSD: cost,
                at: stamp))
    }

    private enum TimestampParse {
        case valid(Date)
        case future
        case absent
    }

    private static func parseTimestamp(of line: [String: Any], now: Date?) -> TimestampParse {
        let parsed: Date?
        if let meta = (line["params"] as? [String: Any])?["_meta"] as? [String: Any],
            let milliseconds = count(meta["agentTimestampMs"])
        {
            // 2001-09-09 to 2286-11-20 in epoch milliseconds.
            guard milliseconds >= 1_000_000_000_000, milliseconds < 10_000_000_000_000 else {
                return .absent
            }
            parsed = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        } else if let seconds = count(line["timestamp"]),
            seconds >= 1_000_000_000, seconds < 10_000_000_000
        {
            parsed = Date(timeIntervalSince1970: Double(seconds))
        } else {
            parsed = nil
        }
        guard let parsed else { return .absent }
        if let now {
            guard parsed <= now.addingTimeInterval(QuotaClock.futureTolerance) else {
                return .future
            }
            return .valid(min(parsed, now))
        }
        return .valid(parsed)
    }

    /// The instant of a line: `params._meta.agentTimestampMs` (milliseconds)
    /// when present, else the top-level `timestamp`, an integer in Unix
    /// SECONDS (measured). Anything outside a plausible range or beyond
    /// `now + QuotaClock.futureTolerance` is rejected (nil).
    static func instant(of line: [String: Any], now: Date? = nil) -> Date? {
        if case .valid(let date) = parseTimestamp(of: line, now: now) {
            return date
        }
        return nil
    }

    private static func retry(
        from state: [String: Any], line: [String: Any], now: Date?
    ) -> Retry {
        guard let type = state["type"] as? String else { return .garbled }
        switch type {
        case "retrying":
            return .retrying
        case "failed", "exhausted":
            guard let flag = state["is_rate_limited"] as? NSNumber,
                CFGetTypeID(flag) == CFBooleanGetTypeID()
            else { return .failedOther }
            return flag.boolValue
                ? .rateLimited(at: instant(of: line, now: now))
                : .failedOther
        default:
            return .garbled
        }
    }

    private static func snapshot(from update: [String: Any]) -> Snapshot {
        guard let tasks = update["tasks"] as? [Any] else { return .garbled }
        var running: [Date?] = []
        for item in tasks {
            guard let task = item as? [String: Any],
                let status = task["status"] as? String
            else { return .garbled }
            if status == "running" {
                running.append(TranscriptTail.timestamp(task["started_at"]))
            }
        }
        return .tasks(running: running)
    }
}
