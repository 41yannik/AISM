import Foundation
import DomainCore

/// Reads Kimi Code's session index and the structural turn log next to it.
///
/// Measured layout: `~/.kimi-code/session_index.jsonl` with `sessionId`,
/// `sessionDir` and `workDir`; per session a wire log at
/// `<sessionDir>/agents/main/wire.jsonl`, one JSON object per line with a
/// `type`, an optional `event.type` and `time` in epoch milliseconds.
///
/// Only `agents/main` is read. The sibling `agents/agent-N` directories are
/// sub-agents, and attributing their work to the session would make an idle
/// session look busy, which is the same trap `isSidechain` guards for Claude.
///
/// Deliberately no `turnFinished`: `step.end` is always followed by
/// `usage.record`, and in 518 of 619 measured cases by another `step.begin`
/// right after, so neither line means the turn is over. They stop the scan as
/// `.indeterminate` instead, which reports "no longer demonstrably working"
/// without claiming completion.
public struct KimiCodeLocalSource: LocalSessionSource {

    public let providerID = "kimi-code"
    public var verification: SourceVerification { .pathsVerifiedOnly }

    static let maxIndexBytes = 512 * 1024
    static let maxSessions = 64
    /// The index is append-only and keeps every session ever created, with no
    /// pid to reconcile against. Without a recency gate a session from days
    /// ago would sit in the panel forever claiming to be live.
    public static let defaultLivenessWindow: TimeInterval = 15 * 60

    private let home: URL
    private let fileSystem: LocalFileSystem
    private let livenessWindow: TimeInterval
    private let window: TranscriptTail.Window
    private let processLocator: any OpenSessionProcessLocating

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileSystem: LocalFileSystem = .live,
        livenessWindow: TimeInterval = KimiCodeLocalSource.defaultLivenessWindow,
        processLocator: any OpenSessionProcessLocating = KimiOpenSessionProcessLocator(),
        window: TranscriptTail.Window = .init()
    ) {
        self.home = home
        self.fileSystem = fileSystem
        self.livenessWindow = livenessWindow
        self.processLocator = processLocator
        self.window = window
    }

    /// The main agent's wire log. Sub-agent logs live beside it and are never
    /// read; see the type comment.
    static func wireURL(sessionDir: String) -> URL {
        URL(fileURLWithPath: sessionDir)
            .appendingPathComponent("agents/main/wire.jsonl")
    }

    /// `…/sessions/<wd_…>/session_<id>/agents/main/wire.jsonl` → `session_<id>`.
    /// The index's `sessionId` keeps the `session_` prefix, so the locator
    /// returns the full component, not the stripped UUID. Any other path — a
    /// command executable, a cwd, a foreign file — returns nil.
    static func sessionID(fromWireURL url: URL) -> String? {
        let components = url.standardizedFileURL.pathComponents
        let count = components.count
        guard count >= 4,
            components[count - 1] == "wire.jsonl",
            components[count - 2] == "main",
            components[count - 3] == "agents"
        else { return nil }
        let name = components[count - 4]
        guard name.hasPrefix("session_"), name.count > "session_".count else { return nil }
        return name
    }

    private var rootDirectory: URL { home.appendingPathComponent(".kimi-code") }
    private var indexURL: URL { rootDirectory.appendingPathComponent("session_index.jsonl") }

    private struct IndexEntry: Decodable {
        let sessionId: String
        let sessionDir: String
        let workDir: String
    }

    public func scan(now: Date, previous: KnownFileFacts = [:]) -> ScanResult {
        guard fileSystem.directoryReadable(rootDirectory),
            let data = fileSystem.readSmallFile(indexURL, Self.maxIndexBytes)
        else {
            return ScanResult(sessions: [], rosterReadable: false)
        }

        var diagnostics = SourceDiagnostics()
        var sessions: [ObservedSession] = []
        let decoder = JSONDecoder()

        struct Candidate {
            let sessionID: String
            let workDir: String
            let wireURL: URL
            let stateFacts: FileFacts
            let wireFacts: FileFacts?
            let fresh: Bool
        }
        var candidates: [Candidate] = []

        // Walk the index backwards. It is append-only, so the newest sessions
        // are at the end; stopping at `maxSessions` from the front would keep
        // the oldest entries ever written and make the provider disappear from
        // the panel once the cap is reached.
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true).reversed() {
            if candidates.count >= Self.maxSessions { break }
            diagnostics.rosterEntries += 1
            guard let entry = try? decoder.decode(IndexEntry.self, from: Data(line)),
                !entry.sessionId.isEmpty
            else {
                diagnostics.linesUnparsable += 1
                continue
            }
            let stateURL = URL(fileURLWithPath: entry.sessionDir)
                .appendingPathComponent("state.json")
            guard let stateFacts = fileSystem.attributes(stateURL) else { continue }
            let wireURL = Self.wireURL(sessionDir: entry.sessionDir)
            let fresh = now.timeIntervalSince(stateFacts.modifiedAt) <= livenessWindow
            candidates.append(
                Candidate(
                    sessionID: entry.sessionId,
                    workDir: entry.workDir,
                    wireURL: wireURL,
                    stateFacts: stateFacts,
                    wireFacts: fileSystem.attributes(wireURL),
                    fresh: fresh))
        }

        // One lsof invocation for the whole roster (5 s cache): map each wire
        // log to the process that demonstrably holds it open. Fail-closed: an
        // empty map only means "no proof", never "no session".
        let located = processLocator.locate(
            rolloutURLs: candidates.map(\.wireURL), now: now)

        for candidate in candidates {
            let key = SessionKey(provider: providerID, providerSessionID: candidate.sessionID)
            let process = located[candidate.sessionID]
            // A wire log a live kimi process holds open stays reported
            // regardless of state.json mtime; otherwise recency is the honest
            // gate (no pid means LifecycleKit cannot reconcile the session).
            guard candidate.fresh || process != nil else { continue }

            var phase = TurnPhase.indeterminate
            var phaseAt = candidate.stateFacts.modifiedAt
            var basis = ObservationBasis.rosterOnly
            var advancedAt = candidate.stateFacts.modifiedAt
            var size = candidate.stateFacts.size

            if let wireFacts = candidate.wireFacts {
                advancedAt = wireFacts.modifiedAt
                size = wireFacts.size
                basis = .growthOnly
                if previous[key.storageKey] == wireFacts {
                    sessions.append(
                        ObservedSession(
                            key: key, pid: process?.pid,
                            processStartTimeMicros: process?.startTimeMicros,
                            cwd: candidate.workDir, workspaceRoot: candidate.workDir,
                            startedAt: nil,
                            phase: .indeterminate, phaseAt: phaseAt,
                            transcriptAdvancedAt: advancedAt, transcriptSize: size,
                            basis: .unchanged,
                            processTree: process?.processTree ?? []))
                    continue
                }
                diagnostics.transcriptsRead += 1
                if let tail = fileSystem.readTail(candidate.wireURL, window.tailBytes) {
                    let outcome = Self.classify(
                        tail: tail.data, startsAtFileStart: tail.startsAtFileStart,
                        window: window)
                    diagnostics.linesUnparsable += outcome.linesUnparsable
                    diagnostics.linesTooLarge += outcome.linesTooLarge
                    if let signal = outcome.signal {
                        phase = signal.phase
                        phaseAt = signal.at
                        basis = .structural
                    }
                }
            }

            sessions.append(
                ObservedSession(
                    key: key, pid: process?.pid,
                    processStartTimeMicros: process?.startTimeMicros,
                    cwd: candidate.workDir, workspaceRoot: candidate.workDir, startedAt: nil,
                    phase: phase, phaseAt: phaseAt,
                    transcriptAdvancedAt: advancedAt, transcriptSize: size,
                    basis: basis,
                    processTree: process?.processTree ?? []))
        }

        return ScanResult(sessions: sessions, rosterReadable: true, diagnostics: diagnostics)
    }

    /// Reads only `type`, `event.type` and `time`. The wire log carries raw
    /// shell commands in `action` and `sessionApprovalRule`, so the allowlist
    /// here is the privacy boundary, not a convenience.
    static func classify(
        tail: Data, startsAtFileStart: Bool, window: TranscriptTail.Window = .init()
    ) -> TranscriptTail.Outcome {
        TranscriptTail.scan(
            tail: tail, startsAtFileStart: startsAtFileStart, window: window
        ) { object in
            guard let type = object["type"] as? String,
                let at = TranscriptTail.epochMilliseconds(object["time"])
            else { return .skip }

            let event = (object["event"] as? [String: Any])?["type"] as? String
            let phase: TurnPhase
            switch (type, event) {
            case ("context.append_loop_event", "tool.call"):
                phase = .toolRunning
            case ("context.append_loop_event", "tool.result"),
                ("context.append_loop_event", "step.begin"),
                ("llm.request", _):
                phase = .modelCallInFlight
            case ("turn.prompt", _):
                phase = .userTurnStarted
            // Measured: `step.end` is always followed by `usage.record`, and
            // that pair is followed by another `step.begin` far more often than
            // by a new prompt. So the step ended, and nothing more is known.
            // Stopping here is what keeps an idle session from reading as busy
            // off the older `llm.request` line below it.
            case ("context.append_loop_event", "step.end"), ("usage.record", _),
                ("turn.cancel", _):
                phase = .indeterminate
            default:
                return .skip
            }
            return .take(
                TranscriptSignal(
                    phase: phase, at: at, isSidechain: false, shape: []))
        }
    }
}

// MARK: - UsageReportingSource

extension KimiCodeLocalSource: UsageReportingSource {
    static let usageReadMaxBytesPerRound = 1 * 1024 * 1024
    static let maxUsageModelLength = 128
    static let unknownUsageModel = "unknown"

    /// Sums numeric token counters from appended `usage.record` lines in
    /// `agents/main/wire.jsonl`. Never reads prompt, tool, or answer text.
    public func scanUsage(now: Date, previous: UsageLedger) -> UsageScanResult {
        guard fileSystem.directoryReadable(rootDirectory),
            let data = fileSystem.readSmallFile(indexURL, Self.maxIndexBytes)
        else {
            return UsageScanResult(sourceReadable: false)
        }

        let decoder = JSONDecoder()
        struct Candidate {
            let sessionID: String
            let wireURL: URL
            let stateFacts: FileFacts
            let wireFacts: FileFacts?
            let fresh: Bool
        }
        var candidates: [Candidate] = []
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true).reversed() {
            if candidates.count >= Self.maxSessions { break }
            guard let entry = try? decoder.decode(IndexEntry.self, from: Data(line)),
                !entry.sessionId.isEmpty
            else { continue }
            let stateURL = URL(fileURLWithPath: entry.sessionDir)
                .appendingPathComponent("state.json")
            guard let stateFacts = fileSystem.attributes(stateURL) else { continue }
            let wireURL = Self.wireURL(sessionDir: entry.sessionDir)
            let fresh = now.timeIntervalSince(stateFacts.modifiedAt) <= livenessWindow
            candidates.append(
                Candidate(
                    sessionID: entry.sessionId,
                    wireURL: wireURL,
                    stateFacts: stateFacts,
                    wireFacts: fileSystem.attributes(wireURL),
                    fresh: fresh))
        }

        let located = processLocator.locate(rolloutURLs: candidates.map(\.wireURL), now: now)
        var samples: [String: SessionUsageSample] = [:]
        var accumulators: [String: UsageAccumulator] = [:]

        for candidate in candidates {
            let process = located[candidate.sessionID]
            guard candidate.fresh || process != nil,
                let wireFacts = candidate.wireFacts
            else { continue }

            let key = SessionKey(provider: providerID, providerSessionID: candidate.sessionID)
            let size = UInt64(max(wireFacts.size, 0))
            var accumulator =
                previous.entries[key.storageKey]
                ?? UsageAccumulator(byteOffset: size, scope: .sinceObservationStart)
            if size < accumulator.byteOffset {
                accumulator = UsageAccumulator(byteOffset: size, scope: .sinceObservationStart)
            }
            if size > accumulator.byteOffset,
                let read = fileSystem.readAppended(
                    candidate.wireURL, accumulator.byteOffset, Self.usageReadMaxBytesPerRound)
            {
                let consumed = Self.foldKimiUsageLines(read.data, into: &accumulator, now: now)
                accumulator.byteOffset += UInt64(
                    UsageByteCursor.advance(
                        consumed: consumed, chunk: read.data,
                        cap: Self.usageReadMaxBytesPerRound))
            }
            accumulators[key.storageKey] = accumulator
            if let usageAt = accumulator.lastUsageAt {
                samples[key.storageKey] = SessionUsageSample(
                    totalsByModel: accumulator.totalsByModel,
                    scope: accumulator.scope,
                    totalsIncomplete: accumulator.totalsIncomplete,
                    observedAt: usageAt)
            }
        }
        return UsageScanResult(samples: samples, accumulators: accumulators, sourceReadable: true)
    }

    /// Folds complete `usage.record` JSONL lines into `accumulator` using only
    /// numeric token fields. Returns the number of bytes consumed.
    @discardableResult
    static func foldKimiUsageLines(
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
            guard !line.isEmpty,
                let object = try? JSONSerialization.jsonObject(with: Data(line))
                    as? [String: Any]
            else { continue }

            let type = object["type"] as? String
            let event = object["event"] as? [String: Any]
            let eventType = event?["type"] as? String
            guard type == "usage.record" || eventType == "usage.record" else { continue }

            let payload = object["payload"] as? [String: Any]
            let usage =
                (object["usage"] as? [String: Any])
                ?? (event?["usage"] as? [String: Any])
                ?? (payload?["usage"] as? [String: Any])
                ?? event
                ?? payload
                ?? object

            let input =
                nonNegativeInt(usage["input_tokens"])
                ?? nonNegativeInt(usage["inputTokens"])
                ?? nonNegativeInt(usage["prompt_tokens"])
                ?? nonNegativeInt(usage["promptTokens"])
                ?? nonNegativeInt(usage["input_other"])
                ?? 0
            let output =
                nonNegativeInt(usage["output_tokens"])
                ?? nonNegativeInt(usage["outputTokens"])
                ?? nonNegativeInt(usage["completion_tokens"])
                ?? nonNegativeInt(usage["completionTokens"])
                ?? 0
            let cacheRead =
                nonNegativeInt(usage["cache_read_input_tokens"])
                ?? nonNegativeInt(usage["cache_read_tokens"])
                ?? nonNegativeInt(usage["input_cache_read"])
                ?? nonNegativeInt(usage["cached_tokens"])
                ?? nonNegativeInt(usage["cacheReadTokens"])
                ?? 0
            let cacheWrite =
                nonNegativeInt(usage["cache_creation_input_tokens"])
                ?? nonNegativeInt(usage["cache_write_tokens"])
                ?? nonNegativeInt(usage["input_cache_creation"])
                ?? nonNegativeInt(usage["cacheWriteTokens"])
                ?? 0
            let delta = UsageTokenTotals(
                inputTokens: input,
                outputTokens: output,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: cacheWrite)
            guard !delta.isEmpty, delta.isPlausible else { continue }

            let rawModel =
                (object["model"] as? String)
                ?? (event?["model"] as? String)
                ?? (payload?["model"] as? String)
                ?? (usage["model"] as? String)
            let model: String = {
                guard let rawModel, !rawModel.isEmpty, rawModel.count <= maxUsageModelLength
                else { return unknownUsageModel }
                return rawModel
            }()

            if accumulator.totalsByModel[model] == nil,
                accumulator.totalsByModel.count >= UsageLedger.maxModelsPerSession
            {
                accumulator.totalsIncomplete = true
                continue
            }
            accumulator.totalsByModel[model] =
                (accumulator.totalsByModel[model] ?? UsageTokenTotals()) + delta
            let lineDate = TranscriptTail.epochMilliseconds(object["time"], now: now) ?? now
            accumulator.lastUsageAt = min(lineDate, now)
        }
        return consumed
    }

    private static func nonNegativeInt(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double >= 0, double == double.rounded(),
            double <= Double(UsageTokenTotals.plausibleCounterMaximum)
        else { return nil }
        return Int(double)
    }
}
