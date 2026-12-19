import Foundation
import DomainCore

/// Reads Qwen Code's per-project chat transcripts.
///
/// Measured layout: `~/.qwen/projects/<slug>/chats/<id>.jsonl` with one JSON
/// object per line carrying `type` (`user` / `assistant` / `tool_result` /
/// `system`), `timestamp` and `cwd`. Beside the transcript an optional
/// `<id>.runtime.json` records the live process identity (`pid`, `work_dir`,
/// `started_at`, `session_id`).
///
/// The session id is the transcript file name (a UUID, matching the
/// `session_id` in `runtime.json`). The `message` and `systemPayload` payloads
/// carry prompt and answer content and are never read: only `type`,
/// `timestamp`, `cwd`, the top-level `model` of the newest assistant record
/// (normalized by `ModelIdentityNormalizer`) and the *kind* of an assistant
/// part (`text` / `thought` / `functionCall`) cross the privacy boundary.
public struct QwenCodeLocalSource: LocalSessionSource {

    public let providerID = "qwen-code"
    public var verification: SourceVerification { .pathsVerifiedOnly }

    static let maxSessions = 64
    static let maxRuntimeBytes = 64 * 1024
    /// The transcript mtime is the only liveness signal for a session whose
    /// runtime.json is absent (or whose pid is dead), so a recency gate keeps
    /// long-finished chats from sitting in the panel claiming to be live.
    public static let defaultLivenessWindow: TimeInterval = 15 * 60

    private let home: URL
    private let fileSystem: LocalFileSystem
    private let livenessWindow: TimeInterval
    private let window: TranscriptTail.Window
    private let processLocator: any RosterSessionProcessLocating

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileSystem: LocalFileSystem = .live,
        livenessWindow: TimeInterval = QwenCodeLocalSource.defaultLivenessWindow,
        processStartTime: any ProcessStartTimeProviding = SysctlProcessStartTime(),
        processLocator: (any RosterSessionProcessLocating)? = nil,
        window: TranscriptTail.Window = .init()
    ) {
        self.home = home
        self.fileSystem = fileSystem
        self.livenessWindow = livenessWindow
        self.processLocator = processLocator ?? RosterSessionProcessLocator(processStartTime: processStartTime)
        self.window = window
    }

    private var rootDirectory: URL { home.appendingPathComponent(".qwen/projects") }

    /// `…/chats/<id>.jsonl` → `…/chats/<id>.runtime.json`.
    static func runtimeURL(for transcript: URL) -> URL {
        transcript.deletingPathExtension().appendingPathExtension("runtime.json")
    }

    /// `<id>.jsonl` → `<id>`. A `.runtime.json` sidecar has a `.json`
    /// extension and is therefore rejected, not misread as a session.
    static func sessionID(fromTranscriptName name: String) -> String? {
        guard name.hasSuffix(".jsonl") else { return nil }
        let stem = String(name.dropLast(".jsonl".count))
        return stem.isEmpty ? nil : stem
    }

    public func scan(now: Date, previous: KnownFileFacts = [:]) -> ScanResult {
        scan(now: now, previous: previous, owners: locateOwners(now: now))
    }

    private func scan(
        now: Date, previous: KnownFileFacts, owners: [String: ProcessIdentity]?
    ) -> ScanResult {
        guard let owners else { return ScanResult(sessions: [], rosterReadable: false) }

        var diagnostics = SourceDiagnostics()
        var sessions: [ObservedSession] = []

        outer: for project in fileSystem.listDirectory(rootDirectory) {
            let chats = project.appendingPathComponent("chats")
            guard fileSystem.directoryReadable(chats) else { continue }
            for transcript in fileSystem.listDirectory(chats) {
                if sessions.count >= Self.maxSessions { break outer }
                guard
                    let sessionID = Self.sessionID(
                        fromTranscriptName: transcript.lastPathComponent)
                else { continue }
                diagnostics.rosterEntries += 1
                guard let facts = fileSystem.attributes(transcript) else { continue }

                let key = SessionKey(provider: providerID, providerSessionID: sessionID)
                let runtime = Self.runtime(
                    from: Self.runtimeURL(for: transcript),
                    fileSystem: fileSystem)

                // The current kernel generation alone does not establish which
                // session owns it. Require the runtime PID to hold this file.
                let owner = owners[transcript.standardizedFileURL.path]
                let binding = owner?.pid == runtime?.pid ? owner : nil
                let pid = binding?.pid
                let startMicros = binding?.startTimeMicros

                // A session whose transcript has aged out is kept only when a
                // live process demonstrably holds its identity; otherwise the
                // recency window is the honest liveness gate.
                let fresh = now.timeIntervalSince(facts.modifiedAt) <= livenessWindow
                guard fresh || pid != nil else { continue }

                var phase = TurnPhase.indeterminate
                var phaseAt = facts.modifiedAt
                var basis = ObservationBasis.growthOnly
                var cwd = runtime?.workDir
                var modelIdentity: ModelIdentity?
                var modelObservedAt: Date?

                if previous[key.storageKey] == facts {
                    sessions.append(
                        ObservedSession(
                            key: key, pid: pid, processStartTimeMicros: startMicros,
                            cwd: cwd, workspaceRoot: cwd, startedAt: runtime?.startedAt,
                            phase: .indeterminate, phaseAt: phaseAt,
                            transcriptAdvancedAt: facts.modifiedAt,
                            transcriptSize: facts.size,
                            basis: .unchanged))
                    continue
                }

                diagnostics.transcriptsRead += 1
                if let tail = fileSystem.readTail(transcript, window.tailBytes) {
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
                    modelIdentity = outcome.modelIdentity
                    modelObservedAt = outcome.modelObservedAt
                    if let cwdFromTail = outcome.cwd, cwd == nil {
                        cwd = cwdFromTail
                    }
                }

                sessions.append(
                    ObservedSession(
                        key: key, pid: pid, processStartTimeMicros: startMicros,
                        cwd: cwd, workspaceRoot: cwd, startedAt: runtime?.startedAt,
                        phase: phase, phaseAt: phaseAt,
                        transcriptAdvancedAt: facts.modifiedAt,
                        transcriptSize: facts.size,
                        basis: basis,
                        modelIdentity: modelIdentity,
                        modelObservedAt: modelObservedAt))
            }
        }

        return ScanResult(sessions: sessions, rosterReadable: true, diagnostics: diagnostics)
    }

    // MARK: Runtime state

    private func locateOwners(now: Date) -> [String: ProcessIdentity]? {
        guard fileSystem.directoryReadable(rootDirectory) else { return nil }
        return processLocator.locate(candidates: processCandidates(), now: now)
    }

    private func processCandidates() -> [RosterProcessCandidate] {
        var candidates: [RosterProcessCandidate] = []
        for project in fileSystem.listDirectory(rootDirectory) {
            let chats = project.appendingPathComponent("chats")
            guard fileSystem.directoryReadable(chats) else { continue }
            for transcript in fileSystem.listDirectory(chats) {
                guard Self.sessionID(fromTranscriptName: transcript.lastPathComponent) != nil,
                    let pid = Self.runtime(from: Self.runtimeURL(for: transcript), fileSystem: fileSystem)?.pid,
                    pid > 0
                else { continue }
                candidates.append(RosterProcessCandidate(file: transcript, pid: pid))
                if candidates.count == Self.maxSessions { return candidates }
            }
        }
        return candidates
    }

    private struct RuntimeState: Decodable {
        let pid: Int32?
        let workDir: String?
        let startedAt: Date?

        private enum CodingKeys: String, CodingKey {
            case pid
            case workDir = "work_dir"
            case startedAt = "started_at"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            pid = try container.decodeIfPresent(Int32.self, forKey: .pid)
            let rawWorkDir = try container.decodeIfPresent(String.self, forKey: .workDir)
            workDir = rawWorkDir?.isEmpty == false ? rawWorkDir : nil
            if let seconds = try container.decodeIfPresent(Double.self, forKey: .startedAt) {
                startedAt = Date(timeIntervalSince1970: seconds)
            } else {
                startedAt = nil
            }
        }
    }

    private static func runtime(from url: URL, fileSystem: LocalFileSystem) -> RuntimeState? {
        guard let data = fileSystem.readSmallFile(url, QwenCodeLocalSource.maxRuntimeBytes),
            let runtime = try? JSONDecoder().decode(RuntimeState.self, from: data)
        else {
            return nil
        }
        return runtime
    }

    // MARK: Classification

    struct QwenOutcome {
        var signal: TranscriptSignal?
        var cwd: String?
        /// From the top-level `model` of the newest assistant record only.
        var modelIdentity: ModelIdentity?
        /// The `timestamp` of that assistant record.
        var modelObservedAt: Date?
        /// True once the newest assistant record was seen, even when its
        /// model was absent or rejected: an older record is never borrowed.
        var sawAssistant = false
        var linesUnparsable = 0
        var linesTooLarge = 0
    }

    /// Reads only `type`, `timestamp`, `cwd`, the top-level `model` of the
    /// newest assistant record and the *kind* of the newest assistant part.
    /// The transcript carries raw prompt and answer text in `message.parts`,
    /// so the allowlist here is the privacy boundary: the part's `text`,
    /// `thought` and `functionCall` values are never touched.
    static func classify(
        tail: Data, startsAtFileStart: Bool, window: TranscriptTail.Window = .init()
    ) -> QwenOutcome {
        var outcome = QwenOutcome()
        let scan = TranscriptTail.scan(
            tail: tail, startsAtFileStart: startsAtFileStart, window: window
        ) { object in
            // Newest line first: the first call sees the current workspace.
            if outcome.cwd == nil, let cwd = object["cwd"] as? String, !cwd.isEmpty {
                outcome.cwd = cwd
            }
            noteModel(of: object, into: &outcome)
            guard let type = object["type"] as? String,
                let at = TranscriptTail.timestamp(object["timestamp"])
            else { return .skip }

            let phase: TurnPhase
            switch type {
            case "user":
                phase = .userTurnStarted
            case "tool_result":
                phase = .modelCallInFlight
            case "assistant":
                guard
                    let parts = (object["message"] as? [String: Any])?["parts"]
                        as? [[String: Any]],
                    let last = parts.last
                else { return .skip }
                if last["functionCall"] != nil {
                    phase = .toolRunning
                } else if last["thought"] != nil {
                    phase = .modelCallInFlight
                } else if last["text"] != nil {
                    phase = .turnFinished
                } else {
                    return .skip
                }
            case "system":
                // file_history_snapshot, ui_telemetry and any future noise.
                return .skip
            default:
                return .skip
            }
            return .take(TranscriptSignal(phase: phase, at: at, isSidechain: false, shape: []))
        }
        outcome.signal = scan.signal
        outcome.linesUnparsable = scan.linesUnparsable
        outcome.linesTooLarge = scan.linesTooLarge
        // The phase walk stops at the newest classifiable line, which can be
        // a user or tool_result record. Only then walk the same bounded tail
        // again for the newest assistant record; its counters are not added
        // twice.
        if !outcome.sawAssistant {
            _ = TranscriptTail.scan(
                tail: tail, startsAtFileStart: startsAtFileStart, window: window
            ) { object in
                noteModel(of: object, into: &outcome)
                return outcome.sawAssistant
                    ? .take(
                        TranscriptSignal(
                            phase: .indeterminate, at: .distantPast, isSidechain: false, shape: []))
                    : .skip
            }
        }
        return outcome
    }

    /// Records the model of the first (newest) assistant record it is handed
    /// and ignores every later one. A missing, non-string or rejected value,
    /// or a record without a readable timestamp, stays absent.
    private static func noteModel(of object: [String: Any], into outcome: inout QwenOutcome) {
        guard !outcome.sawAssistant, object["type"] as? String == "assistant" else { return }
        outcome.sawAssistant = true
        guard let at = TranscriptTail.timestamp(object["timestamp"]) else { return }
        outcome.modelIdentity =
            ModelIdentityNormalizer.normalize(
                vendor: nil, model: object["model"] as? String
            ).identity
        outcome.modelObservedAt = outcome.modelIdentity == nil ? nil : at
    }
}

// MARK: - Usage extraction (ADR-020, amendment 2026-10-08)

extension QwenCodeLocalSource: PollUsageReportingSource {

    /// Per-round read cap, as for Claude: a pathological append is read on
    /// the following rounds instead of all at once.
    static let usageReadMaxBytesPerRound = 1 * 1024 * 1024
    /// A model identifier is a bounded token. A longer value is a payload, so
    /// its usage counts under this key instead of carrying the value.
    static let maxUsageModelLength = 128
    static let unknownUsageModel = "unknown"

    /// Sums the `usageMetadata` of assistant turns appended since the first
    /// observation, per model. Sessions are the ones `scan` reports as live:
    /// a transcript within the liveness window or held by its runtime PID.
    public func scanUsage(now: Date, previous: UsageLedger) -> UsageScanResult {
        scanUsage(now: now, previous: previous, owners: locateOwners(now: now))
    }

    func scanForPoll(
        now: Date, previous: KnownFileFacts
    ) -> (status: ScanResult, usage: (UsageLedger) -> UsageScanResult) {
        let owners = locateOwners(now: now)
        return (
            status: scan(now: now, previous: previous, owners: owners),
            usage: { scanUsage(now: now, previous: $0, owners: owners) }
        )
    }

    private func scanUsage(
        now: Date, previous: UsageLedger, owners: [String: ProcessIdentity]?
    ) -> UsageScanResult {
        guard let owners else { return UsageScanResult(sourceReadable: false) }
        var samples: [String: SessionUsageSample] = [:]
        var accumulators: [String: UsageAccumulator] = [:]
        var visited = 0

        outer: for project in fileSystem.listDirectory(rootDirectory) {
            let chats = project.appendingPathComponent("chats")
            guard fileSystem.directoryReadable(chats) else { continue }
            for transcript in fileSystem.listDirectory(chats) {
                if visited >= Self.maxSessions { break outer }
                guard
                    let sessionID = Self.sessionID(
                        fromTranscriptName: transcript.lastPathComponent),
                    let facts = fileSystem.attributes(transcript)
                else { continue }
                visited += 1
                let runtimePID = Self.runtime(
                    from: Self.runtimeURL(for: transcript), fileSystem: fileSystem)?.pid
                let owner = owners[transcript.standardizedFileURL.path]
                let held = owner != nil && owner?.pid == runtimePID
                let fresh = now.timeIntervalSince(facts.modifiedAt) <= livenessWindow
                guard fresh || held else { continue }

                let key = SessionKey(provider: providerID, providerSessionID: sessionID)
                let size = UInt64(max(facts.size, 0))
                // First contact starts at the current end: no backfill.
                var accumulator =
                    previous.entries[key.storageKey]
                    ?? UsageAccumulator(byteOffset: size, scope: .sinceObservationStart)
                // A shorter file was rotated or truncated: restart at its end.
                if size < accumulator.byteOffset {
                    accumulator = UsageAccumulator(byteOffset: size, scope: .sinceObservationStart)
                }
                if size > accumulator.byteOffset,
                    let read = fileSystem.readAppended(
                        transcript, accumulator.byteOffset, Self.usageReadMaxBytesPerRound)
                {
                    let consumed = Self.foldQwenUsageLines(read.data, into: &accumulator, now: now)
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
        }
        return UsageScanResult(samples: samples, accumulators: accumulators)
    }

    /// Only `type`, the top-level `model` and the numeric `usageMetadata`
    /// fields are declared. `message` (prompt and answer parts) stays
    /// undeclared and unread.
    private struct UsageEnvelope: Decodable {
        let type: String
        let model: String?
        let usageMetadata: UsageNumbers?
    }

    private struct UsageNumbers: Decodable {
        let promptTokenCount: Int?
        let candidatesTokenCount: Int?
        let cachedContentTokenCount: Int?
    }

    /// Folds every complete assistant turn into the accumulator and returns
    /// the bytes consumed up to the last complete line. Mapping: input is the
    /// prompt minus its cached part (never negative), cache read is the
    /// cached part, output is the candidates count.
    @discardableResult
    static func foldQwenUsageLines(
        _ data: Data,
        into accumulator: inout UsageAccumulator,
        now: Date
    ) -> Int {
        var consumed = 0
        var lineStart = data.startIndex
        while lineStart < data.endIndex {
            guard let lineEnd = data[lineStart...].firstIndex(of: 0x0A) else { break }
            let line = data[lineStart..<lineEnd]
            consumed = data.distance(from: data.startIndex, to: data.index(after: lineEnd))
            lineStart = data.index(after: lineEnd)
            guard !line.isEmpty,
                let envelope = try? JSONDecoder().decode(UsageEnvelope.self, from: Data(line)),
                envelope.type == "assistant",
                let rawModel = envelope.model, !rawModel.isEmpty,
                let usage = envelope.usageMetadata
            else { continue }
            let model = rawModel.count <= maxUsageModelLength ? rawModel : unknownUsageModel

            let prompt = max(usage.promptTokenCount ?? 0, 0)
            let cached = max(usage.cachedContentTokenCount ?? 0, 0)
            let delta = UsageTokenTotals(
                inputTokens: max(prompt - cached, 0),
                outputTokens: max(usage.candidatesTokenCount ?? 0, 0),
                cacheReadTokens: cached)
            guard !delta.isEmpty, delta.isPlausible else { continue }

            if accumulator.totalsByModel[model] == nil,
                accumulator.totalsByModel.count >= UsageLedger.maxModelsPerSession
            {
                accumulator.totalsIncomplete = true
                continue
            }
            accumulator.totalsByModel[model] =
                (accumulator.totalsByModel[model]
                    ?? UsageTokenTotals()) + delta
            accumulator.lastUsageAt = now
        }
        return consumed
    }
}
