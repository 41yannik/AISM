import Darwin
import Foundation
import DomainCore

/// Reads Claude Code's own session state.
///
/// Two files, both measured on a reference machine:
///
/// - `~/.claude/sessions/<pid>.json` is a live roster. One file per running
///   session, removed when the session ends. Five files matched five running
///   processes exactly, which makes "roster entry plus live process" a hard
///   statement about existence that needs no hook.
/// - `~/.claude/projects/<slug>/<sessionId>.jsonl` is the transcript. Its
///   newest classifiable line states the turn phase exactly.
///
/// Only `pid`, `sessionId`, `cwd` and `startedAt` are decoded from the roster.
/// The file also carries a `name`, but its provenance is not contractual and
/// the same install writes model-generated `ai-title` lines, so it is left
/// undeclared: a field that is never declared can never be read by accident.
public struct ClaudeCodeLocalSource: LocalSessionSource {

    public let providerID = "claude-code"
    public var verification: SourceVerification { .verifiedOnReferenceMachine }

    /// Roster entries are a few hundred bytes.
    static let maxRosterBytes = 16 * 1024
    /// Mirror of `ProjectionPolicy.backgroundClockSkewTolerance`: a sub-agent
    /// mtime further ahead of the scan clock than this is a clock correction
    /// or a restored file and is dropped instead of announced.
    static let subagentClockSkewTolerance: TimeInterval = 2
    /// Guards against PID reuse: the roster records when the session started,
    /// so a process whose start time disagrees is a different process.
    static let startTimeTolerance: TimeInterval = 60
    /// Bounded fallback when the slug does not resolve.
    static let maxProjectDirectoriesScanned = 64

    private let home: URL
    private let fileSystem: LocalFileSystem
    private let processStartTime: any ProcessStartTimeProviding
    private let processAncestry: any ProcessAncestryProviding
    private let window: TranscriptTail.Window
    private let taskHolderProbe: any BackgroundTaskHolderProbing
    private let taskTempRoot: URL
    private let taskRootIsPrivate: @Sendable (URL) -> Bool

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileSystem: LocalFileSystem = .live,
        processStartTime: any ProcessStartTimeProviding = SysctlProcessStartTime(),
        processAncestry: any ProcessAncestryProviding = SysctlProcessAncestry(),
        window: TranscriptTail.Window = .init(),
        taskHolderProbe: (any BackgroundTaskHolderProbing)? = nil,
        taskTempRoot: URL? = nil,
        taskRootIsPrivate: (@Sendable (URL) -> Bool)? = nil
    ) {
        self.home = home
        self.fileSystem = fileSystem
        self.processStartTime = processStartTime
        self.processAncestry = processAncestry
        self.window = window
        self.taskHolderProbe = taskHolderProbe ?? LsofBackgroundTaskHolderProbe()
        self.taskTempRoot =
            taskTempRoot
            ?? URL(fileURLWithPath: "/private/tmp/claude-\(getuid())")
        self.taskRootIsPrivate = taskRootIsPrivate ?? Self.defaultTaskRootIsPrivate
    }

    private var rosterDirectory: URL { home.appendingPathComponent(".claude/sessions") }
    private var projectsDirectory: URL { home.appendingPathComponent(".claude/projects") }

    /// Whether a roster `cwd` is the directory AISM runs its Claude usage
    /// probe in (`ClaudeUsageQuota.probeDirectory`). Compared literally and
    /// with symlinks resolved, since Claude Code records the real path.
    private func isUsageProbe(cwd: String) -> Bool {
        let probe = ClaudeUsageQuota.probeDirectory(home: home)
        let candidates = [
            probe.standardizedFileURL.path,
            probe.resolvingSymlinksInPath().standardizedFileURL.path,
        ]
        let recorded = URL(fileURLWithPath: cwd).standardizedFileURL.path
        return candidates.contains(recorded)
    }

    private struct RosterEntry: Decodable {
        let pid: Int32
        let sessionId: String
        let cwd: String
        /// Milliseconds since epoch. Unlike `procStart` this is unambiguous.
        let startedAt: Double?
    }

    public func scan(now: Date, previous: KnownFileFacts = [:]) -> ScanResult {
        // Unreadable or absent roster reports "unknown", never "nothing running".
        var diagnostics = SourceDiagnostics()
        guard let live = liveRosterEntries(diagnostics: &diagnostics) else {
            return ScanResult(sessions: [], rosterReadable: false)
        }
        var sessions: [ObservedSession] = []
        let shellObservedAt = liveTaskHolderObservations(
            live: live, now: now, diagnostics: &diagnostics)

        for item in live {
            let entry = item.entry
            let startTimeMicros = item.startTimeMicros
            let boundPID = startTimeMicros != nil ? entry.pid : nil
            let boundTree = startTimeMicros != nil ? processAncestry.ancestry(ofPID: entry.pid) : []

            let key = SessionKey(provider: providerID, providerSessionID: entry.sessionId)
            let startedAt = entry.startedAt.map { Date(timeIntervalSince1970: $0 / 1000) }
            var phase = TurnPhase.indeterminate
            var phaseAt = startedAt ?? now
            var basis = ObservationBasis.rosterOnly
            var advancedAt: Date?
            var size: Int64?

            var backgroundActivityAt: Date?

            if let transcript = Self.transcriptURL(
                home: home, sessionID: entry.sessionId, cwd: entry.cwd, fileSystem: fileSystem),
                let facts = fileSystem.attributes(transcript)
            {
                advancedAt = facts.modifiedAt
                size = facts.size
                basis = .growthOnly
                // Checked on EVERY scan, including the unchanged fast path
                // below: background agents append to their own transcripts
                // while the main transcript sits still, which is exactly the
                // moment this evidence matters.
                backgroundActivityAt = Self.latestSubagentActivity(
                    transcript: transcript, fileSystem: fileSystem, now: now)
                // An unchanged file cannot have a new last line. Skipping the
                // 64 KB tail read and its JSON parse here is what keeps a 1 Hz
                // scan cheap while a session sits between turns.
                if previous[key.storageKey] == facts {
                    sessions.append(
                        ObservedSession(
                            key: key, pid: boundPID, processStartTimeMicros: startTimeMicros,
                            cwd: entry.cwd, workspaceRoot: nil, startedAt: startedAt,
                            phase: .indeterminate, phaseAt: phaseAt,
                            transcriptAdvancedAt: advancedAt, transcriptSize: size,
                            basis: .unchanged,
                            processTree: boundTree,
                            backgroundActivityAt: backgroundActivityAt,
                            backgroundShellObservedAt: shellObservedAt[entry.sessionId]))
                    continue
                }
                diagnostics.transcriptsRead += 1
                if let tail = fileSystem.readTail(transcript, window.tailBytes) {
                    let outcome = TranscriptTail.classify(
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
                    key: key, pid: boundPID, processStartTimeMicros: startTimeMicros,
                    cwd: entry.cwd, workspaceRoot: nil, startedAt: startedAt,
                    phase: phase, phaseAt: phaseAt,
                    transcriptAdvancedAt: advancedAt, transcriptSize: size,
                    basis: basis,
                    processTree: boundTree,
                    backgroundActivityAt: backgroundActivityAt,
                    backgroundShellObservedAt: shellObservedAt[entry.sessionId]))
        }

        return ScanResult(sessions: sessions, rosterReadable: true, diagnostics: diagnostics)
    }

    // MARK: Roster

    private struct LiveRosterEntry {
        let entry: RosterEntry
        /// Nil when the roster entry omitted `startedAt`, leaving the session
        /// unbound rather than trusting an unverified PID against reuse (P2.2).
        let startTimeMicros: Int64?
    }

    /// Roster entries whose process demonstrably exists and matches the start
    /// time the roster recorded. Shared verbatim by `scan` and the usage
    /// channel, so both answer "is this session real?" with the same proof.
    /// nil when the roster directory is unreadable — never an empty list.
    private func liveRosterEntries(diagnostics: inout SourceDiagnostics) -> [LiveRosterEntry]? {
        guard fileSystem.directoryReadable(rosterDirectory) else { return nil }
        let files = fileSystem.listDirectory(rosterDirectory)
            .filter { $0.pathExtension == "json" }
        diagnostics.rosterEntries = files.count

        var result: [LiveRosterEntry] = []
        for file in files {
            guard let data = fileSystem.readSmallFile(file, Self.maxRosterBytes),
                let entry = try? JSONDecoder().decode(RosterEntry.self, from: data),
                entry.pid > 0, Self.isSafeSessionID(entry.sessionId)
            else { continue }
            // AISM's own `get_usage` probe is a Claude Code process with a
            // roster entry for its few seconds of life, but no session.
            if isUsageProbe(cwd: entry.cwd) {
                diagnostics.skippedUsageProbe += 1
                continue
            }

            guard let startTimeMicros = processStartTime.startTimeMicros(of: entry.pid) else {
                // The roster still lists it but the process is gone.
                diagnostics.skippedNotRunning += 1
                continue
            }
            if let startedAtMillis = entry.startedAt {
                let processStartMillis = Double(startTimeMicros) / 1000
                guard
                    abs(processStartMillis - startedAtMillis)
                        <= Self.startTimeTolerance * 1000
                else {
                    diagnostics.skippedPidReuse += 1
                    continue
                }
                result.append(LiveRosterEntry(entry: entry, startTimeMicros: startTimeMicros))
            } else {
                // Without `startedAt` we cannot prove PID reuse did not occur;
                // observe the session unbound instead of binding an unverified PID.
                result.append(LiveRosterEntry(entry: entry, startTimeMicros: nil))
            }
        }
        return result
    }

    // MARK: Background shell task holders (ADR-022)

    private struct TaskDirectoryCandidate {
        let sessionId: String
        let pid: Int32
        let startTimeMicros: Int64
        let directory: URL
    }

    /// Scan time per session id whose `tasks` directory currently has an
    /// owned holder. Only lists directories and stats `*.output` names to
    /// decide whether to probe at all; the probe itself only ever learns
    /// which process holds a path open, never the content behind it
    /// (ADR-022 point 1). One `lsof` call covers every live session's
    /// directory, mirroring the existing process-locator cadence.
    private func liveTaskHolderObservations(
        live: [LiveRosterEntry], now: Date, diagnostics: inout SourceDiagnostics
    ) -> [String: Date] {
        guard taskRootIsPrivate(taskTempRoot) else { return [:] }

        var candidates: [TaskDirectoryCandidate] = []
        for item in live {
            guard let startTimeMicros = item.startTimeMicros else { continue }
            let entry = item.entry
            guard let directory = taskDirectory(for: entry) else { continue }
            let hasOutputFile = fileSystem.listDirectory(directory)
                .contains { $0.pathExtension == "output" }
            guard hasOutputFile else { continue }
            candidates.append(
                TaskDirectoryCandidate(
                    sessionId: entry.sessionId, pid: entry.pid,
                    startTimeMicros: startTimeMicros, directory: directory))
        }
        guard !candidates.isEmpty else { return [:] }

        guard
            let snapshot = taskHolderProbe.holders(
                ofTaskDirectories: candidates.map(\.directory), now: now)
        else { return [:] }

        let allPIDs = Set(live.map { $0.entry.pid })
        var result: [String: Date] = [:]
        for candidate in candidates {
            let otherPIDs = allPIDs.subtracting([candidate.pid])
            let count = BackgroundTaskOwnership.ownedHolderCount(
                holders: snapshot.holders, directory: candidate.directory,
                sessionPID: candidate.pid, otherSessionPIDs: otherPIDs,
                ancestry: { processAncestry.ancestry(ofPID: $0) },
                sessionStartMicros: candidate.startTimeMicros,
                startTimeMicros: { processStartTime.startTimeMicros(of: $0) })
            guard count > 0 else { continue }
            // Stamped with the probe's OWN observation time, never `now`: a
            // cache hit can be seconds old, and crediting it to `now` would
            // let a holder that vanished before the turn even finished read
            // as fresh background evidence.
            result[candidate.sessionId] = snapshot.observedAt
            diagnostics.backgroundShellHolders += count
        }
        return result
    }

    /// `<root>/<cwd-slug>/<sessionId>/tasks`, same direct-then-bounded-scan
    /// rule as `transcriptURL`: the cwd may have moved since the session
    /// temp layout was created.
    private func taskDirectory(for entry: RosterEntry) -> URL? {
        let direct =
            taskTempRoot
            .appendingPathComponent(Self.slug(for: entry.cwd))
            .appendingPathComponent(entry.sessionId)
            .appendingPathComponent("tasks")
        if fileSystem.directoryReadable(direct) { return direct }

        for child in fileSystem.listDirectory(taskTempRoot)
            .prefix(Self.maxProjectDirectoriesScanned)
        {
            let candidate =
                child
                .appendingPathComponent(entry.sessionId)
                .appendingPathComponent("tasks")
            if fileSystem.directoryReadable(candidate) { return candidate }
        }
        return nil
    }

    /// A directory, not a symlink, owned by this process' effective user,
    /// writable by nobody else. AISM never reads another process's
    /// environment to find a relocated temp root (ADR-022 point 6), so this
    /// only ever checks the documented default.
    @Sendable static func defaultTaskRootIsPrivate(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else { return false }
        guard let resourceValues = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]),
            resourceValues.isSymbolicLink != true
        else { return false }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        else { return false }
        guard let ownerID = (attributes[.ownerAccountID] as? NSNumber)?.uint32Value,
            ownerID == geteuid()
        else { return false }
        guard let permissions = (attributes[.posixPermissions] as? NSNumber)?.uint16Value
        else { return false }
        return permissions & 0o022 == 0
    }

    // MARK: Sub-agent activity

    /// Newest mtime across `<sessionId>/subagents/*.jsonl`.
    ///
    /// Running background agents append to these files continuously, so a
    /// fresh mtime is structural evidence that agent work is still happening
    /// after the main turn finished. Deliberately attributes-only: no tail
    /// read, no content, no identity leaves this function — a Date is the
    /// entire result. The files never become sessions of their own (ADR-015);
    /// staleness is judged downstream against `backgroundActiveWindow`.
    ///
    /// Deliberately UNBOUNDED (review finding 2026-08-15): a truncated,
    /// name-ordered sample could permanently miss the one file an active
    /// agent is appending to, which is exactly the confident-but-wrong
    /// "fertig" this evidence exists to prevent. The cost is one stat per
    /// file on a directory the listing already enumerates; the file count is
    /// naturally bounded by the agents a session ever spawned.
    static func latestSubagentActivity(
        transcript: URL,
        fileSystem: LocalFileSystem,
        now: Date
    ) -> Date? {
        let directory = transcript.deletingPathExtension()
            .appendingPathComponent("subagents")
        guard fileSystem.directoryReadable(directory) else { return nil }
        let horizon = now.addingTimeInterval(Self.subagentClockSkewTolerance)
        var latest: Date?
        for file in fileSystem.listDirectory(directory)
        where file.pathExtension == "jsonl" {
            guard let modifiedAt = fileSystem.attributes(file)?.modifiedAt,
                modifiedAt <= horizon
            else { continue }
            if latest.map({ modifiedAt > $0 }) ?? true {
                latest = modifiedAt
            }
        }
        return latest
    }

    // MARK: Transcript lookup

    /// Claude Code derives the project directory by replacing every `/` in the
    /// cwd with `-`. Sub-agent transcripts live in `<sessionId>/subagents/`;
    /// only `latestSubagentActivity` looks there, and it reads attributes,
    /// never content.
    public static func slug(for cwd: String) -> String {
        cwd.replacingOccurrences(of: "/", with: "-")
    }

    static func isSafeSessionID(_ sessionID: String) -> Bool {
        !sessionID.isEmpty
            && sessionID != "."
            && sessionID != ".."
            && !sessionID.contains("..")
            && !sessionID.contains("/")
            && !sessionID.contains("\\")
    }

    /// Resolves `~/.claude/projects/<slug>/<sessionId>.jsonl` for label and
    /// phase readers. Same direct-then-bounded-scan rules as the live roster
    /// path; never opens roster `name`, history, or sub-agent transcripts.
    public static func transcriptURL(
        home: URL,
        sessionID: String,
        cwd: String,
        fileSystem: LocalFileSystem
    ) -> URL? {
        guard isSafeSessionID(sessionID) else { return nil }
        let projectsDirectory = home.appendingPathComponent(".claude/projects")
        let direct =
            projectsDirectory
            .appendingPathComponent(slug(for: cwd))
            .appendingPathComponent("\(sessionID).jsonl")
        if fileSystem.attributes(direct) != nil { return direct }

        // The cwd may have moved since the transcript was created. Look through
        // a bounded number of project directories, never recursively.
        for directory in fileSystem.listDirectory(projectsDirectory)
            .prefix(maxProjectDirectoriesScanned)
        {
            let candidate = directory.appendingPathComponent("\(sessionID).jsonl")
            if fileSystem.attributes(candidate) != nil { return candidate }
        }
        return nil
    }
}

// MARK: - Usage extraction

extension ClaudeCodeLocalSource: UsageReportingSource {

    /// How much one usage scan round may read per transcript. A busy session
    /// appends a few kilobytes a second; the cap protects the pump from a
    /// pathologically large single append, and the ledger simply continues on
    /// the next round.
    static let usageReadMaxBytesPerRound = 1 * 1024 * 1024

    /// `message.model` values that are bookkeeping, not a billable model.
    /// They are dropped rather than priced: a synthetic line has no entry in
    /// any price table, and carrying it would poison every cost with "unknown".
    static let nonBillableModels: Set<String> = ["<synthetic>"]

    public func scanUsage(now: Date, previous: UsageLedger) -> UsageScanResult {
        var diagnostics = SourceDiagnostics()
        guard let live = liveRosterEntries(diagnostics: &diagnostics) else {
            return UsageScanResult(sourceReadable: false)
        }

        var samples: [String: SessionUsageSample] = [:]
        var accumulators: [String: UsageAccumulator] = [:]

        // Account-wide subscription windows from the status-line bridge. They
        // belong to the account, so every live session carries the same
        // snapshot; `AppModel` picks the freshest one per provider.
        let quota = fileSystem.readSmallFile(
            ClaudeQuotaFile.url(home: home), ClaudeQuotaFile.maxBytes
        )
        .flatMap(ClaudeQuotaFile.decode)
        let quotaWindows = quota.map(ClaudeQuotaFile.usageWindows) ?? []
        let quotaObservedAt = quotaWindows.isEmpty ? nil : quota?.observedDate

        for item in live {
            let entry = item.entry
            let key = SessionKey(provider: providerID, providerSessionID: entry.sessionId)
            guard
                let transcript = Self.transcriptURL(
                    home: home, sessionID: entry.sessionId, cwd: entry.cwd,
                    fileSystem: fileSystem),
                let facts = fileSystem.attributes(transcript)
            else { continue }

            let size = UInt64(max(facts.size, 0))
            var accumulator =
                previous.entries[key.storageKey]
                ?? UsageAccumulator(
                    // First contact: start at the current end. Everything before it
                    // predates this observation, and there is no backfill.
                    byteOffset: size, scope: .sinceObservationStart)

            // A transcript shorter than the remembered offset was rotated or
            // truncated: restart at the new end rather than reading nothing ever.
            if size < accumulator.byteOffset {
                accumulator = UsageAccumulator(byteOffset: size, scope: .sinceObservationStart)
            }

            if size > accumulator.byteOffset,
                let read = fileSystem.readAppended(
                    transcript, accumulator.byteOffset, Self.usageReadMaxBytesPerRound)
            {
                let consumed = Self.foldClaudeUsageLines(
                    read.data, into: &accumulator, now: now)
                // Only complete lines count as consumed: a trailing partial
                // line stays unread. A full-cap chunk with no newline is an
                // oversize record and is skipped so later usage is not stalled.
                accumulator.byteOffset += UInt64(
                    UsageByteCursor.advance(
                        consumed: consumed, chunk: read.data,
                        cap: Self.usageReadMaxBytesPerRound))
            }

            accumulators[key.storageKey] = accumulator
            if accumulator.lastUsageAt != nil || !quotaWindows.isEmpty {
                samples[key.storageKey] = SessionUsageSample(
                    totalsByModel: accumulator.totalsByModel,
                    scope: accumulator.scope,
                    // Rate-limit windows exist only for Pro/Max accounts, so
                    // their presence is the account evidence `auto` needs.
                    derivedAccountMode: quotaWindows.isEmpty
                        ? accumulator.derivedAccountMode : .subscription,
                    windows: quotaWindows,
                    totalsIncomplete: accumulator.totalsIncomplete,
                    quotaObservedAt: quotaObservedAt,
                    observedAt: accumulator.lastUsageAt ?? quotaObservedAt ?? now)
            }
        }

        return UsageScanResult(samples: samples, accumulators: accumulators)
    }

    /// Minimal shape of an assistant line's usage block. Everything else in the
    /// line — including every content block — stays undeclared and unread.
    private struct UsageEnvelope: Decodable {
        let type: String
        let message: UsageMessage?
    }

    private struct UsageMessage: Decodable {
        let model: String?
        let usage: UsageNumbers?
    }

    private struct UsageNumbers: Decodable {
        let inputTokens: Int?
        let outputTokens: Int?
        let cacheReadInputTokens: Int?
        let cacheCreationInputTokens: Int?

        private enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
            case cacheReadInputTokens = "cache_read_input_tokens"
            case cacheCreationInputTokens = "cache_creation_input_tokens"
        }
    }

    /// Folds every complete assistant usage line in `data` into the
    /// accumulator, per model, and returns the number of bytes consumed —
    /// everything up to and including the last complete line. A trailing
    /// partial line is left unconsumed so the caller does not advance the
    /// offset past it.
    @discardableResult
    static func foldClaudeUsageLines(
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
                    UsageEnvelope.self, from: Data(line)),
                envelope.type == "assistant",
                let message = envelope.message,
                let usage = message.usage
            else { continue }
            guard let model = message.model,
                !nonBillableModels.contains(model)
            else { continue }

            // Bounded: a session that somehow cycled through more models than
            // this drops the extras instead of growing without limit. The
            // dropped usage can no longer be priced exactly anyway.
            if accumulator.totalsByModel[model] == nil,
                accumulator.totalsByModel.count >= UsageLedger.maxModelsPerSession
            {
                accumulator.totalsIncomplete = true
                continue
            }

            let delta = UsageTokenTotals(
                inputTokens: max(usage.inputTokens ?? 0, 0),
                outputTokens: max(usage.outputTokens ?? 0, 0),
                cacheReadTokens: max(usage.cacheReadInputTokens ?? 0, 0),
                cacheWriteTokens: max(usage.cacheCreationInputTokens ?? 0, 0))
            // An implausible counter is corrupt input: ignore the record.
            guard !delta.isEmpty, delta.isPlausible else { continue }

            let existing = accumulator.totalsByModel[model] ?? UsageTokenTotals()
            accumulator.totalsByModel[model] = existing + delta
            accumulator.lastUsageAt = now
        }
        return consumed
    }
}
