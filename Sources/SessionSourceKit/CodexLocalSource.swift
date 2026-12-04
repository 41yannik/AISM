import Foundation
import DomainCore

/// Reads Codex's rollout transcripts.
///
/// Codex writes `~/.codex/sessions/YYYY/MM/DD/rollout-<ts>-<uuid>.jsonl` with
/// one JSON object per line: `{timestamp, type, payload}`. The `event_msg`
/// payload type states the turn phase directly, which is a cleaner signal than
/// Claude Code's stop reason.
///
/// Codex has no roster file, so liveness still comes from a recency window.
/// When a running Codex process holds a rollout open, the permission-free
/// open-file locator additionally supplies an exact PID and editor ancestry.
/// A closed rollout keeps the documented recency-only fallback.
public struct CodexLocalSource: LocalSessionSource {

    public let providerID = "codex"
    public var verification: SourceVerification { .verifiedOnReferenceMachine }

    /// Rollouts older than this stop being reported as live.
    public static let defaultLivenessWindow: TimeInterval = 15 * 60
    static let maxRolloutsPerDay = 64
    static let maxOpenRolloutsPerScan = 256
    /// Codex writes one `session_meta` object as the first JSONL line. Keep the
    /// read bounded even if a future/corrupt client writes an unexpected blob.
    static let maxHeaderBytes = 64 * 1024

    private let home: URL
    private let fileSystem: LocalFileSystem
    private let livenessWindow: TimeInterval
    private let window: TranscriptTail.Window
    private let calendar: Calendar
    private let processLocator: any OpenSessionProcessLocating

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileSystem: LocalFileSystem = .live,
        livenessWindow: TimeInterval = CodexLocalSource.defaultLivenessWindow,
        processLocator: any OpenSessionProcessLocating =
            CodexOpenSessionProcessLocator(),
        window: TranscriptTail.Window = .init()
    ) {
        self.home = home
        self.fileSystem = fileSystem
        self.livenessWindow = livenessWindow
        self.processLocator = processLocator
        self.window = window
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        self.calendar = calendar
    }

    private var sessionsDirectory: URL { home.appendingPathComponent(".codex/sessions") }

    public func scan(now: Date, previous: KnownFileFacts = [:]) -> ScanResult {
        guard fileSystem.directoryReadable(sessionsDirectory) else {
            return ScanResult(sessions: [], rosterReadable: false)
        }

        var diagnostics = SourceDiagnostics()
        var sessions: [ObservedSession] = []
        var excludedSessions = Set<SessionKey>()
        var candidates: [CodexCandidate] = []
        var seenSessionIDs = Set<String>()

        func consider(_ rollout: URL) {
            diagnostics.rosterEntries += 1
            guard let facts = fileSystem.attributes(rollout) else { return }
            guard
                let sessionID = Self.sessionID(
                    fromRolloutName: rollout.lastPathComponent),
                seenSessionIDs.insert(sessionID).inserted
            else { return }
            let key = SessionKey(provider: providerID, providerSessionID: sessionID)
            switch Self.classifyHeader(
                fileSystem.readFirstLine(rollout, Self.maxHeaderBytes),
                expectedSessionID: sessionID
            ) {
            case .topLevel(let header):
                candidates.append(
                    CodexCandidate(
                        url: rollout, facts: facts, key: key, header: header))
            case .subagent:
                diagnostics.subagentsExcluded += 1
                excludedSessions.insert(key)
            case .unclassified:
                diagnostics.headersUnclassified += 1
            }
        }

        // Today and yesterday only: an unbounded walk over years of history is
        // not something a 1 Hz pump may do. Rollouts are name-sorted then capped
        // at maxRolloutsPerDay (64); a live process on a name-sorted 65th+
        // rollout in the same day is not considered (documented bound).
        for day in [now, now.addingTimeInterval(-24 * 60 * 60)] {
            let directory = dayDirectory(for: day)
            guard fileSystem.directoryReadable(directory) else { continue }
            let rollouts = fileSystem.listDirectory(directory)
                .filter {
                    $0.lastPathComponent.hasPrefix("rollout-")
                        && $0.pathExtension == "jsonl"
                }
                .prefix(Self.maxRolloutsPerDay)

            for rollout in rollouts {
                consider(rollout)
            }
        }

        // The fast date walk cannot see a resumed rollout from an older day,
        // nor a live file beyond the per-day cap. Discover only files that a
        // Codex process currently holds open, then apply the same bounded
        // session_meta proof as every other candidate.
        let openRollouts = processLocator.discoverOpenRolloutURLs(
            sessionsRoot: sessionsDirectory,
            limit: Self.maxOpenRolloutsPerScan,
            now: now)
        for rawURL in openRollouts.prefix(Self.maxOpenRolloutsPerScan) {
            guard
                let rollout = Self.acceptedOpenRolloutURL(
                    rawURL, sessionsRoot: sessionsDirectory)
            else { continue }
            consider(rollout)
        }

        // locate runs over all today/yesterday candidates (up to 128 paths),
        // not only those inside livenessWindow. Cost rises with candidate
        // count vs the previous fresh-only set; still one lsof invocation with
        // paths as argv and a 5 s cache. The trade-off keeps finished-but-open
        // chats from decaying to unknown.
        let located = processLocator.locate(rolloutURLs: candidates.map(\.url), now: now)
        for candidate in candidates {
            // livenessWindow keeps bounding UNVERIFIABLE recency-only rollouts
            // (documented fallback). A rollout a live codex process demonstrably
            // holds open stays reported regardless of mtime: that feeds
            // LocalSourceScanner's 60 s turnFinished reaffirmation so a
            // finished-but-open chat cannot decay to unknown. No false
            // confidence: every scan re-verifies the PID via lsof + start-time;
            // when the process dies the session leaves the roster and the
            // existing processMissing path takes over.
            let fresh = now.timeIntervalSince(candidate.facts.modifiedAt) <= livenessWindow
            guard fresh || located[candidate.key.providerSessionID] != nil else { continue }

            let key = candidate.key
            var phase = TurnPhase.indeterminate
            var phaseAt = candidate.facts.modifiedAt
            var basis = ObservationBasis.growthOnly
            let process = located[key.providerSessionID]

            // An unchanged file cannot have a new last line. Codex keeps up to
            // 64 rollouts per day in reach, so re-reading every tail on a 1 Hz
            // pump was up to 4 MB a second for an answer that had not changed.
            // The scanner carries the previous phase and cwd forward.
            if previous[key.storageKey] == candidate.facts {
                sessions.append(
                    ObservedSession(
                        key: key,
                        pid: process?.pid,
                        processStartTimeMicros: process?.startTimeMicros,
                        cwd: candidate.header.cwd,
                        workspaceRoot: candidate.header.cwd,
                        startedAt: candidate.header.startedAt,
                        phase: .indeterminate, phaseAt: phaseAt,
                        transcriptAdvancedAt: candidate.facts.modifiedAt,
                        transcriptSize: candidate.facts.size,
                        basis: .unchanged,
                        processTree: process?.processTree ?? []))
                continue
            }

            diagnostics.transcriptsRead += 1
            if let tail = fileSystem.readTail(candidate.url, window.tailBytes) {
                let outcome = Self.classify(
                    tail: tail.data,
                    startsAtFileStart: tail.startsAtFileStart,
                    window: window)
                diagnostics.linesUnparsable += outcome.unparsable
                if let signal = outcome.signal {
                    phase = signal.phase
                    phaseAt = signal.at
                    basis = .structural
                }
            }

            sessions.append(
                ObservedSession(
                    key: key,
                    pid: process?.pid,
                    processStartTimeMicros: process?.startTimeMicros,
                    cwd: candidate.header.cwd,
                    workspaceRoot: candidate.header.cwd,
                    startedAt: candidate.header.startedAt,
                    phase: phase, phaseAt: phaseAt,
                    transcriptAdvancedAt: candidate.facts.modifiedAt,
                    transcriptSize: candidate.facts.size,
                    basis: basis,
                    processTree: process?.processTree ?? []))
        }

        return ScanResult(
            sessions: sessions,
            excludedSessions: excludedSessions,
            rosterReadable: true,
            diagnostics: diagnostics)
    }

    // MARK: Parsing

    /// `rollout-2026-07-22T10-38-12-019f88f9-....jsonl` -> the trailing UUID.
    static func sessionID(fromRolloutName name: String) -> String? {
        guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl") else { return nil }
        let stem = String(name.dropFirst("rollout-".count).dropLast(".jsonl".count))
        let parts = stem.split(separator: "-")
        // Timestamp is 6 dash-separated fields, the uuid the remaining 5.
        guard parts.count >= 5 else { return nil }
        let uuid = parts.suffix(5).joined(separator: "-")
        return UUID(uuidString: uuid) != nil ? uuid : nil
    }

    /// Open-file discovery is an untrusted helper boundary. Only canonical,
    /// non-symlinked Codex date paths with a valid rollout UUID may cross it.
    static func acceptedOpenRolloutURL(
        _ url: URL,
        sessionsRoot: URL
    ) -> URL? {
        let root = sessionsRoot.standardizedFileURL
        let candidate = url.standardizedFileURL
        guard
            !candidate.path.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0)
            })
        else { return nil }
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard candidate.path.hasPrefix(prefix) else { return nil }
        guard candidate.resolvingSymlinksInPath().standardizedFileURL == candidate else {
            return nil
        }
        let relative = candidate.path.dropFirst(prefix.count)
        let components = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count == 4,
            components[0].count == 4,
            components[1].count == 2,
            components[2].count == 2,
            components[0].allSatisfy(\.isNumber),
            components[1].allSatisfy(\.isNumber),
            components[2].allSatisfy(\.isNumber),
            sessionID(fromRolloutName: String(components[3])) != nil
        else {
            return nil
        }
        return candidate
    }

    private struct CodexCandidate {
        let url: URL
        let facts: FileFacts
        let key: SessionKey
        let header: CodexHeader
    }

    struct CodexHeader: Equatable {
        var cwd: String?
        var startedAt: Date?
    }

    enum CodexHeaderClassification: Equatable {
        case topLevel(CodexHeader)
        case subagent
        case unclassified
    }

    private struct HeaderEnvelope: Decodable {
        let timestamp: String?
        let type: String
        let payload: HeaderPayload
    }

    private struct HeaderPayload: Decodable {
        let id: String
        let cwd: String?
        let parentThreadID: String?
        let sourceDeclaresSubagent: Bool

        private enum CodingKeys: String, CodingKey {
            case id, cwd, source
            case parentThreadID = "parent_thread_id"
        }

        private enum SourceKeys: String, CodingKey {
            case subagent
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(String.self, forKey: .id)
            cwd = try values.decodeIfPresent(String.self, forKey: .cwd)
            parentThreadID = try values.decodeIfPresent(String.self, forKey: .parentThreadID)
            if let source = try? values.nestedContainer(
                keyedBy: SourceKeys.self, forKey: .source)
            {
                sourceDeclaresSubagent = source.contains(.subagent)
            } else {
                sourceDeclaresSubagent = false
            }
        }
    }

    static func classifyHeader(
        _ firstLine: Data?, expectedSessionID: String
    ) -> CodexHeaderClassification {
        guard let firstLine,
            let envelope = try? JSONDecoder().decode(HeaderEnvelope.self, from: firstLine),
            envelope.type == "session_meta",
            UUID(uuidString: envelope.payload.id) == UUID(uuidString: expectedSessionID)
        else {
            return .unclassified
        }
        let parent = envelope.payload.parentThreadID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if envelope.payload.sourceDeclaresSubagent
            || (parent?.isEmpty == false && parent != expectedSessionID)
        {
            return .subagent
        }
        if parent == expectedSessionID { return .unclassified }
        let cwd = envelope.payload.cwd?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return .topLevel(
            CodexHeader(
                cwd: cwd?.isEmpty == false ? cwd : nil,
                startedAt: TranscriptTail.timestamp(envelope.timestamp)))
    }

    struct CodexOutcome {
        var signal: TranscriptSignal?
        var unparsable = 0
    }

    /// Reads only `type`, `payload.type` and `timestamp` from the bounded tail.
    /// Header metadata is read independently from byte zero, so large rollouts
    /// cannot lose their project or topology. Agent and user message text is
    /// never represented, and neither are tool-call arguments.
    static func classify(
        tail: Data, startsAtFileStart: Bool,
        window: TranscriptTail.Window
    ) -> CodexOutcome {
        var outcome = CodexOutcome()
        let scan = TranscriptTail.scan(
            tail: tail, startsAtFileStart: startsAtFileStart, window: window
        ) { object in
            guard let type = object["type"] as? String,
                let payload = object["payload"] as? [String: Any]
            else { return .skip }

            guard outcome.signal == nil, let kind = payload["type"] as? String,
                let at = TranscriptTail.timestamp(object["timestamp"])
            else { return .skip }

            let phase: TurnPhase
            switch (type, kind) {
            // Codex writes no `*_begin` events, but a `response_item` carrying
            // a call is exactly the edge Claude expresses as `tool_use`: the
            // model asked for a tool and the result has not come back yet.
            case ("response_item", "function_call"),
                ("response_item", "custom_tool_call"),
                ("response_item", "web_search_call"),
                ("response_item", "tool_search_call"):
                phase = .toolRunning
            // The matching output means the tool is done and the model is next.
            case ("response_item", "function_call_output"),
                ("response_item", "custom_tool_call_output"),
                ("response_item", "tool_search_output"):
                phase = .modelCallInFlight
            case ("event_msg", "task_started"), ("event_msg", "user_message"):
                phase = .modelCallInFlight
            // The measured `*_end` forms carry the same meaning as the outputs
            // above and sometimes arrive first.
            case ("event_msg", "exec_command_end"), ("event_msg", "mcp_tool_call_end"),
                ("event_msg", "web_search_end"), ("event_msg", "patch_apply_end"):
                phase = .modelCallInFlight
            case ("event_msg", "task_complete"):
                phase = .turnFinished
            // An aborted turn is not a finished one, but it does end whatever
            // tool call or model call stood below it: the scan stops here as
            // "no longer demonstrably working" (Kimi's `turn.cancel`
            // precedent) instead of walking down to an older `function_call`
            // and reading an interrupted session as busy. Never `turnFinished`
            // and never an error.
            case ("event_msg", "turn_aborted"):
                phase = .indeterminate
            // Deliberately unmapped: `error` is not a state a file may claim
            // (G5 forbids a local error) and its live semantics (retry or
            // final) are unverified; `token_count`, `agent_message` and
            // `agent_reasoning` say nothing about who is waiting for whom.
            default:
                return .skip
            }
            outcome.signal = TranscriptSignal(
                phase: phase, at: at, isSidechain: false, shape: [])
            return .skip
        }
        outcome.unparsable = scan.linesUnparsable
        return outcome
    }

    private func dayDirectory(for date: Date) -> URL {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let year = String(format: "%04d", parts.year ?? 0)
        let month = String(format: "%02d", parts.month ?? 0)
        let day = String(format: "%02d", parts.day ?? 0)
        return
            sessionsDirectory
            .appendingPathComponent(year)
            .appendingPathComponent(month)
            .appendingPathComponent(day)
    }
}

// MARK: - Usage extraction

extension CodexLocalSource: UsageReportingSource {

    /// One usage round may read this much per rollout. Codex totals are
    /// cumulative, so a large file simply continues on the next round and the
    /// figure converges without ever summing anything.
    static let usageReadMaxBytesPerRound = 2 * 1024 * 1024
    static let usageReadMaxIterationsPerRound = 4
    /// Sessions whose model was never declared are still counted; they simply
    /// can never be priced.
    static let unknownModelID = "unknown"

    public func scanUsage(now: Date, previous: UsageLedger) -> UsageScanResult {
        guard fileSystem.directoryReadable(sessionsDirectory) else {
            return UsageScanResult(sourceReadable: false)
        }

        var samples: [String: SessionUsageSample] = [:]
        var accumulators: [String: UsageAccumulator] = [:]

        // Same bounded discovery as the status scan: today and yesterday,
        // capped per day. The open-file locator is deliberately NOT repeated
        // here: usage beyond the fast window is joined away downstream, and a
        // second lsof per poll is not worth it for derived display data.
        var candidates: [(key: SessionKey, url: URL)] = []
        var seenSessionIDs = Set<String>()
        for day in [now, now.addingTimeInterval(-24 * 60 * 60)] {
            let directory = dayDirectory(for: day)
            guard fileSystem.directoryReadable(directory) else { continue }
            for rollout in fileSystem.listDirectory(directory)
                .filter({
                    $0.lastPathComponent.hasPrefix("rollout-")
                        && $0.pathExtension == "jsonl"
                })
                .prefix(Self.maxRolloutsPerDay)
            {
                guard
                    let sessionID = Self.sessionID(
                        fromRolloutName: rollout.lastPathComponent),
                    seenSessionIDs.insert(sessionID).inserted
                else { continue }
                candidates.append(
                    (
                        key: SessionKey(provider: providerID, providerSessionID: sessionID),
                        url: rollout
                    ))
            }
        }

        for candidate in candidates {
            let storageKey = candidate.key.storageKey
            let size = fileSystem.attributes(candidate.url).map { UInt64(max($0.size, 0)) } ?? 0

            var accumulator = previous.entries[storageKey]
            if accumulator == nil {
                // Unknown key: prove topology before reading anything.
                switch Self.classifyHeader(
                    fileSystem.readFirstLine(candidate.url, Self.maxHeaderBytes),
                    expectedSessionID: candidate.key.providerSessionID)
                {
                case .topLevel:
                    // Codex totals are cumulative: starting at byte zero is
                    // not backfill, it is reading the provider's own total.
                    accumulator = UsageAccumulator(
                        byteOffset: 0, scope: .providerSessionTotal)
                case .subagent, .unclassified:
                    continue
                }
            }
            guard var acc = accumulator else { continue }

            if size < acc.byteOffset {
                // Rotated or truncated: restart from zero; the file's own
                // cumulative totals re-establish the figure.
                acc = UsageAccumulator(byteOffset: 0, scope: .providerSessionTotal)
            }

            if size > acc.byteOffset {
                var offset = acc.byteOffset
                for _ in 0..<Self.usageReadMaxIterationsPerRound {
                    guard
                        let read = fileSystem.readAppended(
                            candidate.url, offset, Self.usageReadMaxBytesPerRound)
                    else { break }
                    let consumed = Self.foldCodexUsageLines(
                        read.data, into: &acc, now: now)
                    let advanced = UsageByteCursor.advance(
                        consumed: consumed, chunk: read.data,
                        cap: Self.usageReadMaxBytesPerRound)
                    offset += UInt64(advanced)
                    if advanced == 0 || UInt64(advanced) < UInt64(read.data.count) { break }
                    if read.data.count < Self.usageReadMaxBytesPerRound { break }
                    if offset >= size { break }
                }
                acc.byteOffset = offset
            }

            accumulators[storageKey] = acc
            if acc.totalsByModel.values.contains(where: { !$0.isEmpty })
                || !acc.windows.isEmpty
            {
                samples[storageKey] = SessionUsageSample(
                    totalsByModel: acc.totalsByModel,
                    scope: acc.scope,
                    derivedAccountMode: acc.derivedAccountMode,
                    windows: acc.windows,
                    totalsIncomplete: acc.totalsIncomplete,
                    quotaObservedAt: acc.lastQuotaAt,
                    observedAt: acc.lastUsageAt ?? now)
            }
        }

        return UsageScanResult(samples: samples, accumulators: accumulators)
    }

    // MARK: Line shapes

    /// Envelope for the two usage-bearing line types. Everything else stays
    /// undeclared and unread; agent message text is never representable.
    private struct CodexUsageEnvelope: Decodable {
        let timestamp: String?
        let type: String
        let payload: CodexUsagePayload?
    }

    private struct CodexUsagePayload: Decodable {
        let type: String?
        /// `turn_context` lines declare the model in use.
        let model: String?
        let info: CodexTokenInfo?
        let rateLimits: CodexRateLimits?

        private enum CodingKeys: String, CodingKey {
            case type, model, info
            case rateLimits = "rate_limits"
        }
    }

    private struct CodexTokenInfo: Decodable {
        let totalTokenUsage: CodexTokenUsage?

        private enum CodingKeys: String, CodingKey {
            case totalTokenUsage = "total_token_usage"
        }
    }

    private struct CodexTokenUsage: Decodable {
        let inputTokens: Int?
        let outputTokens: Int?
        let cachedInputTokens: Int?
        let cacheWriteInputTokens: Int?
        /// Billed as output by the provider; folded into output.
        let reasoningOutputTokens: Int?

        private enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
            case cachedInputTokens = "cached_input_tokens"
            case cacheWriteInputTokens = "cache_write_input_tokens"
            case reasoningOutputTokens = "reasoning_output_tokens"
        }
    }

    private struct CodexRateLimits: Decodable {
        let planType: String?
        let credits: CodexCredits?
        let primary: CodexWindowInfo?
        let secondary: CodexWindowInfo?

        private enum CodingKeys: String, CodingKey {
            case credits, primary, secondary
            case planType = "plan_type"
        }
    }

    private struct CodexCredits: Decodable {
        let hasCredits: Bool?

        private enum CodingKeys: String, CodingKey {
            case hasCredits = "has_credits"
        }
    }

    /// Subscription-window state the Codex CLI persists per `token_count`
    /// event. Numeric fields only.
    private struct CodexWindowInfo: Decodable {
        let usedPercent: Double?
        let windowMinutes: Int?
        let resetsAt: Int?

        private enum CodingKeys: String, CodingKey {
            case usedPercent = "used_percent"
            case windowMinutes = "window_minutes"
            case resetsAt = "resets_at"
        }
    }

    /// Folds complete `turn_context` and `token_count` lines into the
    /// accumulator and returns the number of bytes consumed (up to and
    /// including the last complete line). Cumulative semantics: the newest
    /// `total_token_usage` REPLACES the figure, nothing is summed.
    @discardableResult
    static func foldCodexUsageLines(
        _ data: Data,
        into accumulator: inout UsageAccumulator,
        now: Date
    ) -> Int {
        guard !data.isEmpty else { return 0 }
        var consumed = 0
        var lineStart = data.startIndex
        while lineStart < data.endIndex {
            guard let lineEnd = data[lineStart...].firstIndex(of: 0x0A) else { break }
            let line = data[lineStart..<lineEnd]
            consumed = data.distance(from: data.startIndex, to: data.index(after: lineEnd))
            lineStart = data.index(after: lineEnd)
            guard !line.isEmpty else { continue }

            guard
                let envelope = try? JSONDecoder().decode(
                    CodexUsageEnvelope.self, from: Data(line)),
                let payload = envelope.payload,
                let kind = payload.type
            else { continue }
            let parsedAt = TranscriptTail.timestamp(envelope.timestamp, now: now)
            let eventAt = parsedAt ?? now

            switch (envelope.type, kind) {
            case ("turn_context", _):
                if let model = payload.model, !model.isEmpty {
                    Self.rekeyCodexTotals(&accumulator, to: model)
                }
            case ("event_msg", "token_count"):
                if let rateLimits = payload.rateLimits {
                    // Payload-free on purpose: the raw plan string is mapped
                    // onto the enum here and dropped.
                    if rateLimits.planType?.isEmpty == false {
                        accumulator.derivedAccountMode = .subscription
                        accumulator.codexPlan = CodexPlan(planType: rateLimits.planType)
                        // Only the line's own instant: a fallback "now" would
                        // make an old plan look newer than the sign-in.
                        accumulator.codexPlanAt = parsedAt
                    } else if rateLimits.credits?.hasCredits == true {
                        accumulator.derivedAccountMode = .apiCredits
                    }
                    // Window states as the provider wrote them, stamped only
                    // with the line's own bounded timestamp (P2.10): an
                    // unstamped or future-skewed line must never claim `now`
                    // and bypass the sign-in gate or replace a newer reading.
                    if let quotaAt = parsedAt {
                        for info in [rateLimits.primary, rateLimits.secondary].compactMap({ $0 }) {
                            guard let percent = info.usedPercent,
                                let minutes = info.windowMinutes,
                                let window = UsageWindow(
                                    validatedPercent: percent,
                                    windowMinutes: minutes,
                                    resetsAtEpochSeconds: info.resetsAt)
                            else { continue }
                            accumulator.windows.removeAll {
                                $0.windowMinutes == window.windowMinutes
                            }
                            accumulator.windows.append(window)
                            accumulator.lastQuotaAt = quotaAt
                        }
                        accumulator.windows.sort { $0.windowMinutes < $1.windowMinutes }
                        accumulator.windows = Array(
                            accumulator.windows.prefix(
                                UsageLedger.maxWindowsPerSession))
                    }
                }
                guard let usage = payload.info?.totalTokenUsage else { continue }
                let totals = UsageTokenTotals(
                    inputTokens: max(usage.inputTokens ?? 0, 0),
                    outputTokens: UsageTokenTotals.saturatingAdd(
                        max(usage.outputTokens ?? 0, 0),
                        max(usage.reasoningOutputTokens ?? 0, 0)),
                    cacheReadTokens: max(usage.cachedInputTokens ?? 0, 0),
                    cacheWriteTokens: max(usage.cacheWriteInputTokens ?? 0, 0))
                // An implausible cumulative total is corrupt input: keep the
                // previous total instead of showing it.
                guard totals.isPlausible else { continue }
                let model = accumulator.totalsByModel.keys.first ?? Self.unknownModelID
                accumulator.totalsByModel = [model: totals]
                accumulator.lastUsageAt = eventAt
            default:
                continue
            }
        }
        return consumed
    }

    /// Codex reports one cumulative total per session, so the map holds a
    /// single entry. When the model changes, the total moves under the new
    /// model — documented known limitation: a mid-session model switch prices
    /// the whole total at the latest model.
    private static func rekeyCodexTotals(
        _ accumulator: inout UsageAccumulator,
        to model: String
    ) {
        if accumulator.totalsByModel[model] == nil {
            let existing = accumulator.totalsByModel.values.first ?? UsageTokenTotals()
            accumulator.totalsByModel = [model: existing]
        }
    }
}
