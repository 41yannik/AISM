import DomainCore
import Foundation

/// Reads Antigravity's local brain session transcripts structurally.
///
/// Scans `<home>/.gemini/antigravity/brain`, `.gemini/antigravity-ide/brain`,
/// and `.gemini/antigravity-cli/brain` (at most 32 transcript inspections
/// per pass) through `LocalFileSystem`. Only structural keys of
/// `<id>/.system_generated/logs/transcript.jsonl` (`step_index`, `source`,
/// `type`, `status`, `created_at`, `tool_calls[].name`, and parent/subagent
/// conversation identifiers) are inspected. Prompt, thinking, and answer
/// content are never read or stored.
public struct AntigravityLocalSource: LocalSessionSource {

    public let providerID = "antigravity"
    public var verification: SourceVerification { .pathsVerifiedOnly }

    static let maxSessions = 32
    static let maxHeadLineBytes = 64 * 1024
    public static let defaultTailWindow = TranscriptTail.Window(
        tailBytes: 256 * 1024,
        maxLineBytes: 512 * 1024,
        maxLinesScanned: 64)
    public static let defaultLivenessWindow: TimeInterval = 15 * 60
    static let subagentClockSkewTolerance: TimeInterval = 2

    static let brainRelativePaths: [String] = [
        ".gemini/antigravity/brain",
        ".gemini/antigravity-ide/brain",
        ".gemini/antigravity-cli/brain",
    ]

    private final class KnownChildLinks: @unchecked Sendable {
        private let lock = NSLock()
        private var childToParent: [String: String] = [:]

        func parents(of children: Set<String>) -> Set<String> {
            lock.withLock { Set(children.compactMap { childToParent[$0] }) }
        }

        func merge(_ discovered: [String: String], keeping activeIDs: Set<String>) -> [String: String] {
            lock.lock()
            defer { lock.unlock() }
            childToParent = childToParent.filter {
                activeIDs.contains($0.key) || activeIDs.contains($0.value)
            }
            for (child, parent) in discovered where child != parent {
                childToParent[child] = parent
            }
            return childToParent
        }
    }

    private let home: URL
    private let fileSystem: LocalFileSystem
    private let livenessWindow: TimeInterval
    private let window: TranscriptTail.Window
    private let knownLinks = KnownChildLinks()
    private let overflow = OverflowCache()

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileSystem: LocalFileSystem = .live,
        livenessWindow: TimeInterval = AntigravityLocalSource.defaultLivenessWindow,
        window: TranscriptTail.Window = AntigravityLocalSource.defaultTailWindow
    ) {
        self.home = home
        self.fileSystem = fileSystem
        self.livenessWindow = livenessWindow
        self.window = window
    }

    static func brainDirectories(home: URL) -> [URL] {
        brainRelativePaths.map { home.appendingPathComponent($0) }
    }

    static func transcriptURL(sessionDirectory: URL) -> URL {
        sessionDirectory
            .appendingPathComponent(".system_generated/logs/transcript.jsonl")
    }

    private struct Candidate {
        let sessionID: String
        let transcriptURL: URL
        let facts: FileFacts
    }

    private struct Inspected {
        let candidate: Candidate
        let head: HeadInfo
        let tail: TailClassification?
    }

    /// Only parsed structural facts survive the poll. Refresh changed cached
    /// sessions first, while reserving a quarter of the read budget for files
    /// still waiting to be inspected (including evicted cache entries).
    private final class OverflowCache: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Inspected] = []
        private var waiting: [String] = []
        private var refreshing: [String] = []

        func inspect(_ candidates: [Candidate], changedKnownIDs: Set<String>, read: (Candidate) -> Inspected) -> [Inspected] {
            lock.withLock {
                let byID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.sessionID, $0) })
                let changed = Set(
                    items.compactMap { item -> String? in
                        let id = item.candidate.sessionID
                        guard let current = byID[id],
                            current.facts != item.candidate.facts
                                || current.transcriptURL != item.candidate.transcriptURL
                        else { return nil }
                        return id
                    })
                items.removeAll { item in
                    let id = item.candidate.sessionID
                    return byID[id] == nil || changed.contains(id)
                }
                let cached = Set(items.map { $0.candidate.sessionID })
                refreshing.removeAll { byID[$0] == nil || cached.contains($0) }
                let alreadyRefreshing = Set(refreshing)
                let changedUncached = changed.union(changedKnownIDs).subtracting(cached)
                refreshing += candidates.map(\.sessionID).filter { changedUncached.contains($0) && !alreadyRefreshing.contains($0) }
                let priority = Set(refreshing)
                waiting.removeAll { byID[$0] == nil || cached.contains($0) || priority.contains($0) }
                let known = cached.union(priority).union(waiting)
                waiting += candidates.map(\.sessionID).filter { !known.contains($0) }

                let reserve = min(waiting.count, maxSessions / 4)
                let refreshCount = min(refreshing.count, maxSessions - reserve)
                let waitCount = min(waiting.count, maxSessions - refreshCount)
                let refreshBatch = refreshing.prefix(refreshCount).compactMap { byID[$0] }
                let waitBatch = waiting.prefix(waitCount).compactMap { byID[$0] }
                refreshing.removeFirst(refreshCount)
                waiting.removeFirst(waitCount)
                let refreshed = refreshBatch.map(read)
                let discovered = waitBatch.map(read)
                // A failed read remains deferred and gets another turn in the
                // same queue. Old structural facts must not describe a change.
                refreshing += refreshed.filter { $0.tail == nil }.map { $0.candidate.sessionID }
                waiting += discovered.filter { $0.tail == nil }.map { $0.candidate.sessionID }
                let result = items + (refreshed + discovered).filter { $0.tail != nil }
                items = Array(result.suffix(256))
                return result
            }
        }

        func clear() {
            lock.withLock {
                items.removeAll()
                waiting.removeAll()
                refreshing.removeAll()
            }
        }
    }

    private struct Roster {
        let deferred: Set<SessionKey>
        let inspected: [Inspected]
        let candidates: [Candidate]
        let diagnostics: SourceDiagnostics
    }

    private func readTokenStore() -> AntigravitySessionTokenStore? {
        fileSystem.readSmallFile(
            AntigravityQuotaFile.sessionUsageURL(home: home),
            AntigravityQuotaFile.maxSessionStoreBytes
        ).flatMap(AntigravityQuotaFile.decodeSessionStore)
    }

    public func scan(now: Date, previous: KnownFileFacts = [:]) -> ScanResult {
        guard let roster = inspectRoster(now: now, previous: previous) else {
            return ScanResult(sessions: [], rosterReadable: false)
        }
        return scan(now: now, previous: previous, roster: roster, tokenStore: readTokenStore())
    }

    private func inspectRoster(
        now: Date, previous: KnownFileFacts, polling: Bool = false
    ) -> Roster? {
        let roots = Self.brainDirectories(home: home)
        let readableRoots = roots.filter { fileSystem.directoryReadable($0) }
        guard !readableRoots.isEmpty else { return nil }

        var diagnostics = SourceDiagnostics()
        var byID: [String: Candidate] = [:]
        for root in readableRoots {
            for directory in fileSystem.listDirectory(root) {
                let sessionID = directory.lastPathComponent
                guard GrokLocalSource.isSafeSessionID(sessionID) else { continue }
                let transcript = Self.transcriptURL(sessionDirectory: directory)
                guard let facts = fileSystem.attributes(transcript) else { continue }
                diagnostics.rosterEntries += 1
                if let existing = byID[sessionID], existing.facts.modifiedAt >= facts.modifiedAt {
                    continue
                }
                byID[sessionID] = Candidate(
                    sessionID: sessionID, transcriptURL: transcript, facts: facts)
            }
        }

        let candidates = byID.values.sorted { lhs, rhs in
            if lhs.facts.modifiedAt != rhs.facts.modifiedAt {
                return lhs.facts.modifiedAt > rhs.facts.modifiedAt
            }
            return lhs.sessionID < rhs.sessionID
        }

        func read(_ candidate: Candidate) -> Inspected {
            let head = readHeadInfo(transcriptURL: candidate.transcriptURL, now: now)
            let key = SessionKey(provider: providerID, providerSessionID: candidate.sessionID)
            let tail: TailClassification?
            if polling || previous[key.storageKey] != candidate.facts {
                diagnostics.transcriptsRead += 1
                tail = fileSystem.readTail(candidate.transcriptURL, window.tailBytes).map { bytes in
                    Self.classify(
                        tail: bytes.data, startsAtFileStart: bytes.startsAtFileStart,
                        window: window, now: now)
                }
                if let tail {
                    diagnostics.linesUnparsable += tail.outcome.linesUnparsable
                    diagnostics.linesTooLarge += tail.outcome.linesTooLarge
                }
            } else {
                tail = nil
            }
            return Inspected(candidate: candidate, head: head, tail: tail)
        }
        let recent = candidates.filter { now.timeIntervalSince($0.facts.modifiedAt) <= livenessWindow }
        let recentIDs = Set(recent.map(\.sessionID))
        let parents = knownLinks.parents(of: recentIDs)
        let eligible = candidates.filter { recentIDs.contains($0.sessionID) || parents.contains($0.sessionID) }
        let inspected: [Inspected]
        if polling && eligible.count > Self.maxSessions {
            let changedKnownIDs = Set(
                eligible.compactMap { candidate -> String? in
                    let key = SessionKey(provider: providerID, providerSessionID: candidate.sessionID)
                    guard let old = previous[key.storageKey], old != candidate.facts else { return nil }
                    return candidate.sessionID
                })
            inspected = overflow.inspect(eligible, changedKnownIDs: changedKnownIDs, read: read)
        } else {
            if polling { overflow.clear() }
            let selected = eligible + candidates.filter { !recentIDs.contains($0.sessionID) && !parents.contains($0.sessionID) }
            inspected = selected.prefix(Self.maxSessions).map(read).filter { item in
                let key = SessionKey(provider: providerID, providerSessionID: item.candidate.sessionID)
                return item.tail != nil || (!polling && previous[key.storageKey] == item.candidate.facts)
            }
        }
        let inspectedIDs = Set(inspected.map { $0.candidate.sessionID })
        let deferred = Set(
            eligible.filter { !inspectedIDs.contains($0.sessionID) }
                .map { SessionKey(provider: providerID, providerSessionID: $0.sessionID) })
        return Roster(deferred: deferred, inspected: inspected, candidates: eligible, diagnostics: diagnostics)
    }

    private func scan(
        now: Date, previous: KnownFileFacts, roster: Roster?, tokenStore: AntigravitySessionTokenStore?
    ) -> ScanResult {
        guard let roster else { return ScanResult(sessions: [], rosterReadable: false) }
        let inspected = roster.inspected
        var diagnostics = roster.diagnostics
        var discoveredChildToParent: [String: String] = [:]
        let activeIDs = Set(inspected.map { $0.candidate.sessionID })
            .union(roster.deferred.map(\.providerSessionID))

        for item in inspected {
            let id = item.candidate.sessionID
            let children = item.head.childIDs.union(item.tail?.childIDs ?? [])
            for child in children where child != id { discoveredChildToParent[child] = id }
        }

        let childToParent = knownLinks.merge(discoveredChildToParent, keeping: activeIDs)
        let horizon = now.addingTimeInterval(Self.subagentClockSkewTolerance)
        var excluded = Set<SessionKey>()
        var parentBackgroundAt: [String: Date] = [:]

        for candidate in roster.candidates {
            let id = candidate.sessionID
            guard let parentID = childToParent[id] else { continue }
            excluded.insert(SessionKey(provider: providerID, providerSessionID: id))
            diagnostics.subagentsExcluded += 1
            if candidate.facts.modifiedAt <= horizon {
                let current = parentBackgroundAt[parentID]
                if current.map({ candidate.facts.modifiedAt > $0 }) ?? true {
                    parentBackgroundAt[parentID] = candidate.facts.modifiedAt
                }
            }
        }

        var sessions: [ObservedSession] = []
        for item in inspected {
            let id = item.candidate.sessionID
            let key = SessionKey(provider: providerID, providerSessionID: id)
            if excluded.contains(key) { continue }

            let backgroundAt = parentBackgroundAt[id]
            let latestTouch = max(item.candidate.facts.modifiedAt, backgroundAt ?? .distantPast)
            guard now.timeIntervalSince(latestTouch) <= livenessWindow else { continue }

            let cwd = tokenStore?.sessions[id]?.cwd
            if previous[key.storageKey] == item.candidate.facts {
                sessions.append(
                    ObservedSession(
                        key: key,
                        pid: nil,
                        processStartTimeMicros: nil,
                        cwd: cwd,
                        workspaceRoot: cwd,
                        startedAt: item.head.startedAt,
                        phase: .indeterminate,
                        phaseAt: min(item.candidate.facts.modifiedAt, now),
                        transcriptAdvancedAt: item.candidate.facts.modifiedAt,
                        transcriptSize: item.candidate.facts.size,
                        basis: .unchanged,
                        backgroundActivityAt: backgroundAt))
                continue
            }

            var phase = TurnPhase.indeterminate
            var phaseAt = min(item.candidate.facts.modifiedAt, now)
            var basis = ObservationBasis.growthOnly
            if let signal = item.tail?.outcome.signal {
                phase = signal.phase
                phaseAt = min(signal.at, now)
                basis = .structural
            }

            sessions.append(
                ObservedSession(
                    key: key,
                    pid: nil,
                    processStartTimeMicros: nil,
                    cwd: cwd,
                    workspaceRoot: cwd,
                    startedAt: item.head.startedAt,
                    phase: phase,
                    phaseAt: phaseAt,
                    transcriptAdvancedAt: item.candidate.facts.modifiedAt,
                    transcriptSize: item.candidate.facts.size,
                    basis: basis,
                    backgroundActivityAt: backgroundAt))
        }

        return ScanResult(
            sessions: sessions,
            excludedSessions: excluded, deferredSessions: roster.deferred,
            rosterReadable: true,
            diagnostics: diagnostics)
    }

    // MARK: Structural transcript parsing

    private struct HeadInfo {
        var startedAt: Date?
        var childIDs: Set<String>
    }

    private func readHeadInfo(transcriptURL: URL, now: Date) -> HeadInfo {
        guard let line = fileSystem.readFirstLine(transcriptURL, Self.maxHeadLineBytes),
            let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
        else {
            return HeadInfo(startedAt: nil, childIDs: [])
        }
        return HeadInfo(
            startedAt: TranscriptTail.timestamp(object["created_at"], now: now),
            childIDs: Self.extractChildIDs(from: object))
    }

    struct TailClassification {
        var outcome: TranscriptTail.Outcome
        var childIDs: Set<String>
    }

    /// Reads ONLY structural keys (`step_index`, `source`, `type`, `status`,
    /// `created_at`, `tool_calls[].name`, and structural `send_message` recipient IDs).
    /// Never reads `content`, `thinking`, `prompt`, `message`, or `text`.
    static func classify(
        tail: Data,
        startsAtFileStart: Bool,
        window: TranscriptTail.Window = AntigravityLocalSource.defaultTailWindow,
        now: Date? = nil
    ) -> TailClassification {
        var childIDs = Set<String>()
        var chosenSignal: TranscriptSignal?

        let outcome = TranscriptTail.scan(
            tail: tail, startsAtFileStart: startsAtFileStart, window: window
        ) { object in
            childIDs.formUnion(extractChildIDs(from: object))

            if chosenSignal == nil,
                let signal = stepSignal(from: object, now: now)
            {
                chosenSignal = signal
            }
            // Keep scanning bounded tail lines to pick up subagent links.
            return .skip
        }

        var merged = outcome
        merged.signal = chosenSignal
        return TailClassification(outcome: merged, childIDs: childIDs)
    }

    private static func stepSignal(from object: [String: Any], now: Date?) -> TranscriptSignal? {
        guard let type = object["type"] as? String,
            let at = TranscriptTail.timestamp(object["created_at"], now: now)
        else { return nil }
        let status = (object["status"] as? String)?.uppercased()

        switch type {
        case "USER_INPUT":
            return TranscriptSignal(
                phase: .userTurnStarted, at: at, isSidechain: false, shape: [])
        case "PLANNER_RESPONSE":
            let toolNames = extractToolNames(from: object)
            if status == "ERROR" {
                return TranscriptSignal(
                    phase: .indeterminate, at: at, isSidechain: false, shape: [])
            }
            if !toolNames.isEmpty {
                if toolNames.contains("ask_permission") {
                    return TranscriptSignal(
                        phase: .awaitingUserPermission, at: at, isSidechain: false, shape: .toolUse)
                }
                // A pending question, a blocking notification or a swarm wait
                // is the client waiting, not a tool running. Without hooks the
                // transcript cannot say which, so it claims nothing.
                if !Set(toolNames).isDisjoint(with: ["ask_question", "notify_user", "swarm_wait"]) {
                    return TranscriptSignal(
                        phase: .indeterminate, at: at, isSidechain: false, shape: .toolUse)
                }
                return TranscriptSignal(
                    phase: .toolRunning, at: at, isSidechain: false, shape: .toolUse)
            }
            if status == "DONE" {
                return TranscriptSignal(
                    phase: .turnFinished, at: at, isSidechain: false, shape: .text)
            }
            return TranscriptSignal(
                phase: .modelCallInFlight, at: at, isSidechain: false, shape: [])
        case "TOOL_RESPONSE", "GENERIC":
            if status == "DONE" {
                return TranscriptSignal(
                    phase: .modelCallInFlight, at: at, isSidechain: false, shape: .toolResult)
            }
            return TranscriptSignal(phase: .toolRunning, at: at, isSidechain: false, shape: .toolResult)
        default:
            return nil
        }
    }

    private static func extractToolNames(from object: [String: Any]) -> [String] {
        guard let calls = object["tool_calls"] as? [[String: Any]] else { return [] }
        return calls.compactMap { $0["name"] as? String }
    }

    private static func extractChildIDs(from object: [String: Any]) -> Set<String> {
        var ids = Set<String>()
        guard let calls = object["tool_calls"] as? [[String: Any]] else { return ids }
        for call in calls {
            let name = call["name"] as? String
            if name == "send_message",
                let args = call["args"] as? [String: Any],
                let recipient = args["Recipient"] as? String,
                GrokLocalSource.isSafeSessionID(recipient)
            {
                ids.insert(recipient)
            }
            if name == "invoke_subagent" {
                for key in ["subagent_conversation_id", "conversation_id", "conversationId"] {
                    if let value = call[key] as? String, GrokLocalSource.isSafeSessionID(value) {
                        ids.insert(value)
                    }
                }
            }
        }
        return ids
    }
}

// MARK: - UsageReportingSource

extension AntigravityLocalSource: PollUsageReportingSource {
    public func scanUsage(now: Date, previous: UsageLedger) -> UsageScanResult {
        let roster = inspectRoster(now: now, previous: [:])
        return scanUsage(now: now, roster: roster, tokenStore: readTokenStore())
    }

    func scanForPoll(
        now: Date, previous: KnownFileFacts
    ) -> (status: ScanResult, usage: (UsageLedger) -> UsageScanResult) {
        // Usage shares the bounded inspection roster and can also refresh
        // provider numbers for previously known deferred sessions.
        let roster = inspectRoster(now: now, previous: previous, polling: true)
        let tokenStore = readTokenStore()
        return (
            status: scan(now: now, previous: previous, roster: roster, tokenStore: tokenStore),
            usage: { _ in
                scanUsage(now: now, roster: roster, tokenStore: tokenStore, knownKeys: Set(previous.keys))
            }
        )
    }

    private func scanUsage(
        now: Date, roster: Roster?, tokenStore: AntigravitySessionTokenStore?, knownKeys: Set<String> = []
    ) -> UsageScanResult {
        let quota =
            fileSystem.readSmallFile(
                AntigravityQuotaFile.url(home: home), AntigravityQuotaFile.maxBytes
            )
            .flatMap(AntigravityQuotaFile.decode)
        let quotaWindows = quota.map { AntigravityQuotaFile.usageWindows(from: $0, now: now) } ?? []
        let quotaObservedAt = quotaWindows.isEmpty ? nil : quota?.observedDate

        let scanResult = scan(now: now, previous: [:], roster: roster, tokenStore: tokenStore)
        guard scanResult.rosterReadable || !quotaWindows.isEmpty || tokenStore != nil else {
            return UsageScanResult(sourceReadable: false)
        }

        var samples: [String: SessionUsageSample] = [:]
        let keys = Set(scanResult.sessions.map(\.key)).union(
            scanResult.deferredSessions.filter { knownKeys.contains($0.storageKey) && !scanResult.excludedSessions.contains($0) })
        for key in keys {
            let id = key.providerSessionID
            var totalsByModel: [String: UsageTokenTotals] = [:]
            var observedAt = quotaObservedAt ?? now
            if let entry = tokenStore?.sessions[id],
                entry.observedDate <= now.addingTimeInterval(QuotaClock.futureTolerance),
                !entry.totals.isEmpty, entry.totals.isPlausible
            {
                let modelKey = entry.modelID ?? "unknown"
                totalsByModel[modelKey] = entry.totals
                observedAt = min(entry.observedDate, now)
            }
            guard !totalsByModel.isEmpty || !quotaWindows.isEmpty else { continue }
            samples[key.storageKey] = SessionUsageSample(
                totalsByModel: totalsByModel,
                scope: .providerSessionTotal,
                derivedAccountMode: quotaWindows.isEmpty ? nil : .subscription,
                windows: quotaWindows,
                quotaObservedAt: quotaObservedAt,
                observedAt: observedAt)
        }

        // Also surface fresh status-line sessions not yet present in brain dirs.
        if let tokenStore {
            for (sessionID, entry) in tokenStore.sessions {
                guard GrokLocalSource.isSafeSessionID(sessionID) else { continue }
                let key = SessionKey(provider: providerID, providerSessionID: sessionID)
                guard samples[key.storageKey] == nil,
                    entry.observedDate <= now.addingTimeInterval(QuotaClock.futureTolerance),
                    now.timeIntervalSince(entry.observedDate) <= livenessWindow,
                    !entry.totals.isEmpty, entry.totals.isPlausible
                else { continue }
                let modelKey = entry.modelID ?? "unknown"
                samples[key.storageKey] = SessionUsageSample(
                    totalsByModel: [modelKey: entry.totals],
                    scope: .providerSessionTotal,
                    derivedAccountMode: quotaWindows.isEmpty ? nil : .subscription,
                    windows: quotaWindows,
                    quotaObservedAt: quotaObservedAt,
                    observedAt: min(entry.observedDate, now))
            }
        }

        return UsageScanResult(samples: samples, accumulators: [:], sourceReadable: true)
    }
}
