import Darwin
import DomainCore
import Foundation

/// Reads Grok's live session roster at `<grokHome>/active_sessions.json` and
/// the structural turn file at
/// `<grokHome>/sessions/<percent-encoded-cwd>/<session_id>/events.jsonl`.
///
/// `<grokHome>` resolves `GROK_HOME` when it points to a valid user-owned
/// absolute directory, otherwise `<home>/.grok`. Live `grok` processes holding
/// `events.jsonl` or `updates.jsonl` open (for example `grok agent stdio`) are
/// also discovered via `GrokOpenSessionDiscovering` even when omitted from
/// `active_sessions.json`.
public struct GrokLocalSource: LocalSessionSource {

    public let providerID = "grok"
    public var verification: SourceVerification { .pathsVerifiedOnly }

    /// Bounded so a corrupted or enormous roster cannot pin memory.
    static let maxRosterBytes = 256 * 1024
    static let maxSessions = 64
    /// Bound directory fallback when the encoded cwd path does not resolve.
    static let maxSessionDirectoriesScanned = 64

    private let home: URL
    private let grokHome: URL
    private let fileSystem: LocalFileSystem
    private let processStartTime: any ProcessStartTimeProviding
    private let processAncestry: any ProcessAncestryProviding
    private let processLocator: any RosterSessionProcessLocating
    private let openSessionDiscoverer: any GrokOpenSessionDiscovering
    private let window: TranscriptTail.Window
    private let processChildTable: any ProcessChildTableProviding
    private let backgroundTracker: GrokBackgroundTaskTracker
    private let rosterProcesses = GrokRosterProcessMemory()

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileSystem: LocalFileSystem = .live,
        processStartTime: any ProcessStartTimeProviding = SysctlProcessStartTime(),
        processAncestry: any ProcessAncestryProviding = SysctlProcessAncestry(),
        processLocator: (any RosterSessionProcessLocating)? = nil,
        openSessionDiscoverer: (any GrokOpenSessionDiscovering)? = nil,
        window: TranscriptTail.Window = .init(),
        processChildTable: any ProcessChildTableProviding = LibprocProcessChildTable(),
        backgroundReadBytesPerScan: Int? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        grokRootIsValid: (@Sendable (URL) -> Bool)? = nil
    ) {
        self.processChildTable = processChildTable
        self.backgroundTracker = GrokBackgroundTaskTracker(
            readBytesPerScan: backgroundReadBytesPerScan ?? GrokBackgroundTaskTracker.defaultReadBytesPerScan)
        self.home = home
        self.grokHome = Self.resolvedGrokHome(
            home: home,
            environment: environment,
            isUserOwnedAbsoluteDirectory: grokRootIsValid ?? Self.defaultIsUserOwnedAbsoluteDirectory)
        self.fileSystem = fileSystem
        self.processStartTime = processStartTime
        self.processAncestry = processAncestry
        self.processLocator = processLocator ?? RosterSessionProcessLocator(processStartTime: processStartTime)
        self.openSessionDiscoverer =
            openSessionDiscoverer
            ?? GrokOpenSessionProcessLocator(
                processStartTime: processStartTime,
                processAncestry: processAncestry)
        self.window = window
    }

    static func resolvedGrokHome(
        home: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isUserOwnedAbsoluteDirectory: (URL) -> Bool = defaultIsUserOwnedAbsoluteDirectory
    ) -> URL {
        if let raw = environment["GROK_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
            raw.hasPrefix("/")
        {
            let candidate = URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL
            if candidate.path != "/", isUserOwnedAbsoluteDirectory(candidate) {
                return candidate
            }
        }
        return home.appendingPathComponent(".grok", isDirectory: true)
    }

    @Sendable static func defaultIsUserOwnedAbsoluteDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else { return false }
        guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey]),
            values.isSymbolicLink != true
        else { return false }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            let ownerID = (attributes[.ownerAccountID] as? NSNumber)?.uint32Value,
            ownerID == geteuid()
        else { return false }
        return true
    }

    private var rosterURL: URL {
        grokHome.appendingPathComponent("active_sessions.json")
    }

    private var sessionsRoot: URL {
        grokHome.appendingPathComponent("sessions")
    }

    private struct RosterEntry: Decodable {
        let sessionID: String
        let pid: Int32
        let cwd: String
        let openedAt: String?

        enum CodingKeys: String, CodingKey {
            case sessionID = "session_id"
            case pid
            case cwd
            case openedAt = "opened_at"
        }
    }

    public func scan(now: Date, previous: KnownFileFacts = [:]) -> ScanResult {
        // Unreadable or absent roster reports "unknown", never "nothing running".
        // A roster over the size cap is reported as such: it is unreadable for
        // absence purposes but not a loss of the observation channel.
        let rosterEntries: [RosterEntry]?
        if let data = fileSystem.readSmallFile(rosterURL, Self.maxRosterBytes),
            let decoded = try? JSONDecoder().decode([RosterEntry].self, from: data)
        {
            rosterEntries = decoded
        } else {
            rosterEntries = nil
        }

        let oversized =
            rosterEntries == nil
            && (fileSystem.attributes(rosterURL)?.size ?? 0) > Int64(Self.maxRosterBytes)
        let discovered: [DiscoveredGrokSession] =
            fileSystem.directoryReadable(sessionsRoot)
            ? openSessionDiscoverer.discoverOpenSessions(
                sessionsRoot: sessionsRoot, limit: Self.maxSessions, now: now)
            : []

        guard let entries = rosterEntries else {
            guard !discovered.isEmpty else {
                return ScanResult(sessions: [], rosterReadable: false, rosterOversized: oversized)
            }
            var diagnostics = SourceDiagnostics()
            var childTable: [Int32: [Int32]]?
            var sessions: [ObservedSession] = []
            for item in discovered {
                if sessions.count >= Self.maxSessions { break }
                sessions.append(
                    observeDiscoveredSession(
                        item, now: now, previous: previous,
                        childTable: &childTable, diagnostics: &diagnostics))
            }
            backgroundTracker.prune(keeping: Set(sessions.map(\.key.storageKey)))
            return ScanResult(
                sessions: sessions, rosterReadable: false,
                rosterOversized: oversized, diagnostics: diagnostics)
        }

        var diagnostics = SourceDiagnostics(rosterEntries: entries.count)
        var sessions: [ObservedSession] = []
        var seenSessionIDs = Set<String>()
        // Listed entries whose PID the kernel does not run. This is the only
        // negative statement this adapter makes: Grok's roster still claims the
        // session, the kernel refutes the process. Entries Grok removed carry
        // no kernel evidence and are not listed here; neither are entries past
        // `maxSessions`, which the loop below never examines.
        var processGone = Set<SessionKey>()
        // Running entries examined this scan with the kernel generation of
        // their roster PID, remembered so a later removal can be checked
        // against the kernel (B7, removed-entry leg).
        var listedProcesses: [String: ProcessIdentity] = [:]
        // Built on first need and shared by every session of this scan.
        var childTable: [Int32: [Int32]]?
        let candidates = entries.prefix(Self.maxSessions).compactMap { entry -> RosterProcessCandidate? in
            guard entry.pid > 0, !entry.sessionID.isEmpty,
                let file = resolveEventsURL(sessionID: entry.sessionID, cwd: entry.cwd)
            else { return nil }
            return RosterProcessCandidate(file: file, pid: entry.pid)
        }
        let owners = processLocator.locate(candidates: candidates, now: now)

        for entry in entries {
            if sessions.count >= Self.maxSessions { break }
            guard entry.pid > 0, Self.isSafeSessionID(entry.sessionID) else {
                diagnostics.linesUnparsable += 1
                continue
            }
            guard let rosterStart = processStartTime.startTimeMicros(of: entry.pid) else {
                diagnostics.skippedNotRunning += 1
                processGone.insert(SessionKey(provider: providerID, providerSessionID: entry.sessionID))
                continue
            }
            listedProcesses[entry.sessionID] = ProcessIdentity(pid: entry.pid, startTimeMicros: rosterStart)
            seenSessionIDs.insert(entry.sessionID)

            let key = SessionKey(provider: providerID, providerSessionID: entry.sessionID)
            let startedAt = entry.openedAt.flatMap(Self.parseOpenedAt)
            let eventsURL = resolveEventsURL(sessionID: entry.sessionID, cwd: entry.cwd)
            let owner = eventsURL.flatMap { owners[$0.standardizedFileURL.path] }
            let binding = owner?.pid == entry.pid ? owner : nil
            let tree = binding.map { processAncestry.ancestry(ofPID: $0.pid) } ?? []
            var phase = TurnPhase.indeterminate
            var phaseAt = startedAt ?? now
            var basis = ObservationBasis.rosterOnly
            var advancedAt: Date?
            var size: Int64?
            // Read on every scan, even when events.jsonl is unchanged: a
            // running background task changes no turn edge, and the stamp must
            // keep advancing with the scan time (ADR-022, G1). The tracker
            // keeps reading so a locator dropout costs no catch-up, but the
            // stamp is reported only for a BOUND session: the roster pid must
            // demonstrably hold this session's events file. Without that
            // binding the roster entry and the process table may describe two
            // different sessions, and a stamp would attribute one session's
            // tasks to another.
            let backgroundShellAt = backgroundShellStamp(
                sessionKey: key.storageKey, eventsURL: eventsURL, pid: entry.pid, now: now,
                childTable: &childTable
            )
            .flatMap { binding == nil ? nil : $0 }

            if let events = eventsURL,
                let facts = fileSystem.attributes(events)
            {
                advancedAt = facts.modifiedAt
                size = facts.size
                basis = .growthOnly
                // An unchanged file cannot have a new last line. Skipping the
                // tail read keeps a 1 Hz scan cheap between turns.
                if previous[key.storageKey] == facts {
                    sessions.append(
                        ObservedSession(
                            key: key, pid: binding?.pid, processStartTimeMicros: binding?.startTimeMicros,
                            cwd: entry.cwd, workspaceRoot: entry.cwd, startedAt: startedAt,
                            phase: .indeterminate, phaseAt: phaseAt,
                            transcriptAdvancedAt: advancedAt, transcriptSize: size,
                            basis: .unchanged,
                            processTree: tree,
                            backgroundShellObservedAt: backgroundShellAt))
                    continue
                }
                diagnostics.transcriptsRead += 1
                if let tail = fileSystem.readTail(events, window.tailBytes) {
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
                    key: key, pid: binding?.pid, processStartTimeMicros: binding?.startTimeMicros,
                    cwd: entry.cwd, workspaceRoot: entry.cwd, startedAt: startedAt,
                    phase: phase, phaseAt: phaseAt,
                    transcriptAdvancedAt: advancedAt, transcriptSize: size,
                    basis: basis,
                    processTree: tree,
                    backgroundShellObservedAt: backgroundShellAt))
        }

        for item in discovered where !seenSessionIDs.contains(item.sessionID) {
            if sessions.count >= Self.maxSessions { break }
            seenSessionIDs.insert(item.sessionID)
            sessions.append(
                observeDiscoveredSession(
                    item, now: now, previous: previous,
                    childTable: &childTable, diagnostics: &diagnostics))
        }

        backgroundTracker.prune(keeping: Set(sessions.map(\.key.storageKey)))
        let removedGone = rosterProcesses.update(
            listed: listedProcesses, rosterIDs: Set(entries.map(\.sessionID)), now: now,
            startTime: { processStartTime.startTimeMicros(of: $0) })
        return ScanResult(
            sessions: sessions, rosterReadable: true,
            processGoneSessions: processGone,
            removedProcessGoneSessions: Set(
                removedGone.map { SessionKey(provider: providerID, providerSessionID: $0) }),
            diagnostics: diagnostics)
    }

    private func observeDiscoveredSession(
        _ item: DiscoveredGrokSession,
        now: Date,
        previous: KnownFileFacts,
        childTable: inout [Int32: [Int32]]?,
        diagnostics: inout SourceDiagnostics
    ) -> ObservedSession {
        let key = SessionKey(provider: providerID, providerSessionID: item.sessionID)
        let backgroundShellAt = backgroundShellStamp(
            sessionKey: key.storageKey, eventsURL: item.eventsURL, pid: item.process.pid, now: now,
            childTable: &childTable)
        var phase = TurnPhase.indeterminate
        var phaseAt = now
        var basis = ObservationBasis.rosterOnly
        var advancedAt: Date?
        var size: Int64?

        if let facts = fileSystem.attributes(item.eventsURL) {
            advancedAt = facts.modifiedAt
            size = facts.size
            basis = .growthOnly
            if previous[key.storageKey] == facts {
                return ObservedSession(
                    key: key,
                    pid: item.process.pid,
                    processStartTimeMicros: item.process.startTimeMicros,
                    cwd: item.cwd,
                    workspaceRoot: item.cwd,
                    startedAt: nil,
                    phase: .indeterminate,
                    phaseAt: phaseAt,
                    transcriptAdvancedAt: advancedAt,
                    transcriptSize: size,
                    basis: .unchanged,
                    processTree: item.process.processTree,
                    backgroundShellObservedAt: backgroundShellAt)
            }
            diagnostics.transcriptsRead += 1
            if let tail = fileSystem.readTail(item.eventsURL, window.tailBytes) {
                let outcome = Self.classify(
                    tail: tail.data, startsAtFileStart: tail.startsAtFileStart, window: window)
                diagnostics.linesUnparsable += outcome.linesUnparsable
                diagnostics.linesTooLarge += outcome.linesTooLarge
                if let signal = outcome.signal {
                    phase = signal.phase
                    phaseAt = signal.at
                    basis = .structural
                }
            }
        }

        return ObservedSession(
            key: key,
            pid: item.process.pid,
            processStartTimeMicros: item.process.startTimeMicros,
            cwd: item.cwd,
            workspaceRoot: item.cwd,
            startedAt: nil,
            phase: phase,
            phaseAt: phaseAt,
            transcriptAdvancedAt: advancedAt,
            transcriptSize: size,
            basis: basis,
            processTree: item.process.processTree,
            backgroundShellObservedAt: backgroundShellAt)
    }

    // MARK: Path resolution

    /// Grok stores the cwd as a single directory name with `/` → `%2F`
    /// (measured: `%2FUsers%2Ftester%2F…`). Unreserved RFC 3986 characters
    /// stay literal; everything else is percent-encoded.
    static func percentEncodedCwd(_ cwd: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return cwd.addingPercentEncoding(withAllowedCharacters: allowed) ?? cwd
    }

    /// A roster session id becomes a path component: only a plain identifier is
    /// accepted (letters, digits, dot, underscore, hyphen; 1 to 128 characters;
    /// no "..", no separators), so an id can never leave the sessions tree.
    static func isSafeSessionID(_ id: String) -> Bool {
        guard (1...128).contains(id.utf8.count), id != ".", !id.contains("..") else { return false }
        return id.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A) || byte == 0x2E || byte == 0x5F || byte == 0x2D
        }
    }

    /// Direct events path under a resolved Grok home directory.
    static func eventsURL(grokHome: URL, cwd: String, sessionID: String) -> URL {
        let encoded = percentEncodedCwd(cwd)
        // Join via path strings so a leading `%2F` is not re-encoded.
        let path =
            grokHome
            .appendingPathComponent("sessions")
            .path + "/" + encoded + "/" + sessionID + "/events.jsonl"
        return URL(fileURLWithPath: path)
    }

    /// Direct events path for tests and the common case.
    static func eventsURL(home: URL, cwd: String, sessionID: String) -> URL {
        eventsURL(
            grokHome: home.appendingPathComponent(".grok", isDirectory: true),
            cwd: cwd,
            sessionID: sessionID)
    }

    private func resolveEventsURL(sessionID: String, cwd: String) -> URL? {
        guard Self.isSafeSessionID(sessionID) else { return nil }
        let direct = Self.eventsURL(grokHome: grokHome, cwd: cwd, sessionID: sessionID)
        if fileSystem.attributes(direct) != nil { return direct }

        // Cwd may have moved, or encoding may differ slightly. Bound scan:
        // sessions/<cwd-dir>/<session_id>/events.jsonl.
        guard fileSystem.directoryReadable(sessionsRoot) else { return nil }
        var match: URL?
        for cwdDirectory in fileSystem.listDirectory(sessionsRoot)
            .prefix(Self.maxSessionDirectoriesScanned)
        {
            let candidate = URL(
                fileURLWithPath:
                    cwdDirectory.path + "/" + sessionID + "/events.jsonl")
            if fileSystem.attributes(candidate) != nil {
                guard match == nil else { return nil }
                match = candidate
            }
        }
        return match
    }

    // MARK: Background tasks (ADR-022, G1)

    /// Slack in seconds around a task's reported start: the Grok process may
    /// have started up to `startSlack` after the task's stamp, and the task's
    /// process starts within [-startSlack, +processWindow] of it.
    static let startSlack: TimeInterval = 2
    static let processWindow: TimeInterval = 5

    /// A running snapshot counts only with live evidence that belongs to THIS
    /// Grok process: Grok started no later than the tasks, and every running
    /// task pairs with its own distinct child or grandchild of the Grok pid
    /// (the measured shape is grok, shell, task) that started within the
    /// task's window. A snapshot nobody completed (killed task, Grok crashed
    /// or resumed in a new pid) therefore ends with its processes. Anything
    /// unreadable, unpaired or reparented is no evidence.
    private func backgroundShellStamp(
        sessionKey: String, eventsURL: URL?, pid: Int32, now: Date,
        childTable: inout [Int32: [Int32]]?
    ) -> Date? {
        guard let events = eventsURL else { return nil }
        let updates = events.deletingLastPathComponent()
            .appendingPathComponent("updates.jsonl")
        guard
            case .tasks(let running)? = backgroundTracker.snapshot(
                sessionKey: sessionKey, updates: updates, fileSystem: fileSystem, now: now),
            !running.isEmpty,
            let grokStartMicros = processStartTime.startTimeMicros(of: pid)
        else { return nil }
        let table = childTable ?? processChildTable.childTable()
        childTable = table
        let grokStart = Date(timeIntervalSince1970: Double(grokStartMicros) / 1_000_000)
        var tasks: [Date] = []
        for started in running {
            // A task without a readable start, or one that predates this Grok
            // process, belongs to a different process or cannot be paired.
            guard let started, grokStart <= started.addingTimeInterval(Self.startSlack) else {
                return nil
            }
            tasks.append(started)
        }
        // Only processes inside some task's window can belong to a task. The
        // measured chain is grok, shell, task and both the shell and the task
        // start inside the window, so a chain counts once, at its top: a
        // grandchild whose parent also qualifies is dropped. Otherwise one
        // live task would offer two candidates and could cover a second,
        // dead running task.
        let lowest = (tasks.min() ?? now).addingTimeInterval(-Self.startSlack)
        let highest = (tasks.max() ?? now).addingTimeInterval(Self.processWindow)
        func start(of child: Int32) -> Date? {
            processStartTime.startTimeMicros(of: child)
                .map { Date(timeIntervalSince1970: Double($0) / 1_000_000) }
                .flatMap { $0 >= lowest && $0 <= highest ? $0 : nil }
        }
        var tops: [Date] = []
        for child in table[pid] ?? [] {
            let childStart = start(of: child)
            if let childStart { tops.append(childStart) }
            for grandchild in table[child] ?? [] where childStart == nil {
                if let grandStart = start(of: grandchild) { tops.append(grandStart) }
            }
        }
        let candidates = tops.sorted()
        // Equal-width windows sorted by start: greedily giving each task the
        // earliest unused process in its window finds a pairing if one exists.
        var next = 0
        for started in tasks.sorted() {
            let lower = started.addingTimeInterval(-Self.startSlack)
            let upper = started.addingTimeInterval(Self.processWindow)
            while next < candidates.count, candidates[next] < lower { next += 1 }
            guard next < candidates.count, candidates[next] <= upper else { return nil }
            next += 1
        }
        return now
    }

    // MARK: Events classification

    /// Reads only `type`, `phase`, and `ts`. Content/message/text keys are
    /// never declared and never stored.
    static func classify(
        tail: Data, startsAtFileStart: Bool, window: TranscriptTail.Window = .init(),
        now: Date? = nil
    ) -> TranscriptTail.Outcome {
        // Permission edges come in pairs and the scan runs backwards, so the
        // resolution is always seen BEFORE the request it answers. One bool is
        // enough: measured over the full local corpus (2958 requests), no file
        // ever held two permission requests open at the same time, and request
        // and resolution were always adjacent.
        var sawResolution = false
        return TranscriptTail.scan(
            tail: tail, startsAtFileStart: startsAtFileStart, window: window
        ) { object in
            guard let type = object["type"] as? String else { return .skip }
            // Only structural keys. `ts` is Grok's timestamp field name.
            // A stamp beyond the clock tolerance is rejected, not clamped:
            // clamping would turn a bogus future `ts` into fresh evidence.
            let at =
                TranscriptTail.timestamp(object["ts"], now: now)
                ?? TranscriptTail.timestamp(object["timestamp"], now: now)
            guard let at else { return .skip }

            if type == "permission_resolved" {
                // Whatever request stands below this line has been answered,
                // including a denied one. Not a turn edge by itself.
                sawResolution = true
                return .skip
            }
            if type == "permission_requested" {
                if sawResolution {
                    // Answered above. Consume the pair and keep looking for the
                    // phase the session actually returned to.
                    sawResolution = false
                    return .skip
                }
                return .take(
                    TranscriptSignal(
                        phase: .awaitingUserPermission, at: at, isSidechain: false, shape: []))
            }

            guard let phase = mapPhase(type: type, phase: object["phase"] as? String) else {
                return .skip
            }
            return .take(TranscriptSignal(phase: phase, at: at, isSidechain: false, shape: []))
        }
    }

    /// - Returns: `nil` when the line has no status meaning, which keeps the
    ///   scan walking towards older lines. Permission edges are not handled
    ///   here: they need pair state, so `classify` owns them.
    private static func mapPhase(type: String, phase: String?) -> TurnPhase? {
        switch type {
        case "turn_ended":
            return .turnFinished
        case "turn_started":
            return .userTurnStarted
        case "first_token", "loop_started":
            return .modelCallInFlight
        case "tool_started":
            return .toolRunning
        case "tool_completed":
            // Tool finished; model call is typically next (Claude: tool_result).
            return .modelCallInFlight
        case "phase_changed":
            switch phase {
            case "waiting_for_model", "streaming_text", "streaming_reasoning":
                return .modelCallInFlight
            case "tool_execution":
                return .toolRunning
            case "permission_prompt":
                // Measured: this fires exactly once per `permission_requested`
                // and always directly above it. The request says the same thing
                // more precisely and can be paired with its resolution, so this
                // line carries no information of its own.
                return nil
            default:
                return nil
            }
        default:
            return nil
        }
    }

    private static let fractionalISO8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plainISO8601 = ISO8601DateFormatter()

    static func parseOpenedAt(_ raw: String) -> Date? {
        fractionalISO8601.date(from: raw) ?? plainISO8601.date(from: raw)
    }
}

// MARK: - Usage (ADR-021 addendum)

extension GrokLocalSource: UsageReportingSource {
    /// Numbers only, for live sessions: the newest `turn_completed` totals
    /// (session totals, never summed), Grok's own cost figure, and a
    /// rate-limit flag with its timestamp. A roster entry whose process is
    /// gone is skipped, so nothing here describes a dead session.
    public func scanUsage(now: Date, previous: UsageLedger) -> UsageScanResult {
        let entries: [RosterEntry]?
        if let data = fileSystem.readSmallFile(rosterURL, Self.maxRosterBytes),
            let decoded = try? JSONDecoder().decode([RosterEntry].self, from: data)
        {
            entries = decoded
        } else {
            entries = nil
        }

        let discovered: [DiscoveredGrokSession] =
            fileSystem.directoryReadable(sessionsRoot)
            ? openSessionDiscoverer.discoverOpenSessions(
                sessionsRoot: sessionsRoot, limit: Self.maxSessions, now: now)
            : []

        guard entries != nil || !discovered.isEmpty else {
            return UsageScanResult(sourceReadable: false)
        }

        var targets: [(sessionID: String, eventsURL: URL)] = []
        var seen = Set<String>()
        if let entries {
            for entry in entries.prefix(Self.maxSessions) {
                guard entry.pid > 0, Self.isSafeSessionID(entry.sessionID),
                    processStartTime.startTimeMicros(of: entry.pid) != nil,
                    let events = resolveEventsURL(sessionID: entry.sessionID, cwd: entry.cwd)
                else { continue }
                seen.insert(entry.sessionID)
                targets.append((entry.sessionID, events))
            }
        }
        for item in discovered where !seen.contains(item.sessionID) {
            if targets.count >= Self.maxSessions { break }
            seen.insert(item.sessionID)
            targets.append((item.sessionID, item.eventsURL))
        }

        var samples: [String: SessionUsageSample] = [:]
        for target in targets {
            let key = SessionKey(provider: providerID, providerSessionID: target.sessionID)
            let updates = target.eventsURL.deletingLastPathComponent()
                .appendingPathComponent("updates.jsonl")
            guard
                let view = backgroundTracker.view(
                    sessionKey: key.storageKey, updates: updates,
                    fileSystem: fileSystem, now: now)
            else { continue }
            var totals: [String: UsageTokenTotals] = [:]
            var incomplete = false
            var cost: Double?
            // Unstamped usage lines stay at `.distantPast` so they never beat
            // stamped sessions in newest-session selection (P2.9).
            var observedAt = Date.distantPast
            if case .reported(let usage)? = view.usage {
                totals = usage.totalsByModel
                incomplete = usage.totalsIncomplete
                cost = usage.costUSD
                if let stamp = usage.at,
                    stamp <= now.addingTimeInterval(QuotaClock.futureTolerance)
                {
                    observedAt = min(stamp, now)
                }
            }
            var rateLimitedAt: Date?
            if case .rateLimited(let at?)? = view.retry,
                at <= now.addingTimeInterval(QuotaClock.futureTolerance)
            {
                rateLimitedAt = min(at, now)
            }
            let hasTokens = totals.values.contains(where: { !$0.isEmpty })
            guard hasTokens || rateLimitedAt != nil else { continue }
            if observedAt == .distantPast, let rateLimitedAt {
                observedAt = rateLimitedAt
            }
            samples[key.storageKey] = SessionUsageSample(
                totalsByModel: totals, scope: .providerSessionTotal,
                totalsIncomplete: incomplete, observedAt: observedAt,
                providerReportedCostUSD: cost, rateLimitedAt: rateLimitedAt)
        }
        return UsageScanResult(samples: samples, accumulators: [:], sourceReadable: true)
    }
}
