import DomainCore
import Foundation

/// Reads Antigravity's local brain session transcripts structurally.
///
/// Scans `<home>/.gemini/antigravity/brain`, `.gemini/antigravity-ide/brain`,
/// and `.gemini/antigravity-cli/brain` (capped at the 32 newest session
/// directories) through `LocalFileSystem`. Only structural keys of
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

    public func scan(now: Date, previous: KnownFileFacts = [:]) -> ScanResult {
        let roots = Self.brainDirectories(home: home)
        let readableRoots = roots.filter { fileSystem.directoryReadable($0) }
        guard !readableRoots.isEmpty else {
            return ScanResult(sessions: [], rosterReadable: false)
        }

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

        let candidates = Array(
            byID.values
                .sorted { lhs, rhs in
                    if lhs.facts.modifiedAt != rhs.facts.modifiedAt {
                        return lhs.facts.modifiedAt > rhs.facts.modifiedAt
                    }
                    return lhs.sessionID < rhs.sessionID
                }
                .prefix(Self.maxSessions))

        struct Inspected {
            let candidate: Candidate
            let startedAt: Date?
            let outcome: TranscriptTail.Outcome?
            let unchanged: Bool
        }

        var inspected: [Inspected] = []
        var discoveredChildToParent: [String: String] = [:]
        let activeIDs = Set(candidates.map(\.sessionID))

        for candidate in candidates {
            let key = SessionKey(provider: providerID, providerSessionID: candidate.sessionID)
            let headInfo = readHeadInfo(transcriptURL: candidate.transcriptURL, now: now)
            for child in headInfo.childIDs where child != candidate.sessionID {
                discoveredChildToParent[child] = candidate.sessionID
            }

            if previous[key.storageKey] == candidate.facts {
                inspected.append(
                    Inspected(
                        candidate: candidate,
                        startedAt: headInfo.startedAt,
                        outcome: nil,
                        unchanged: true))
                continue
            }

            diagnostics.transcriptsRead += 1
            var tailOutcome: TranscriptTail.Outcome?
            var tailChildren = headInfo.childIDs

            if let tail = fileSystem.readTail(candidate.transcriptURL, window.tailBytes) {
                let parsed = Self.classify(
                    tail: tail.data,
                    startsAtFileStart: tail.startsAtFileStart,
                    window: window,
                    now: now)
                tailOutcome = parsed.outcome
                tailChildren.formUnion(parsed.childIDs)
                diagnostics.linesUnparsable += parsed.outcome.linesUnparsable
                diagnostics.linesTooLarge += parsed.outcome.linesTooLarge
            }

            for child in tailChildren where child != candidate.sessionID {
                discoveredChildToParent[child] = candidate.sessionID
            }

            inspected.append(
                Inspected(
                    candidate: candidate,
                    startedAt: headInfo.startedAt,
                    outcome: tailOutcome,
                    unchanged: false))
        }

        let childToParent = knownLinks.merge(discoveredChildToParent, keeping: activeIDs)
        let horizon = now.addingTimeInterval(Self.subagentClockSkewTolerance)
        var excluded = Set<SessionKey>()
        var parentBackgroundAt: [String: Date] = [:]

        for item in inspected {
            let id = item.candidate.sessionID
            guard let parentID = childToParent[id] else { continue }
            excluded.insert(SessionKey(provider: providerID, providerSessionID: id))
            diagnostics.subagentsExcluded += 1
            if item.candidate.facts.modifiedAt <= horizon {
                let current = parentBackgroundAt[parentID]
                if current.map({ item.candidate.facts.modifiedAt > $0 }) ?? true {
                    parentBackgroundAt[parentID] = item.candidate.facts.modifiedAt
                }
            }
        }

        let tokenStore =
            fileSystem.readSmallFile(
                AntigravityQuotaFile.sessionUsageURL(home: home),
                AntigravityQuotaFile.maxSessionStoreBytes
            )
            .flatMap(AntigravityQuotaFile.decodeSessionStore)

        var sessions: [ObservedSession] = []
        for item in inspected {
            let id = item.candidate.sessionID
            let key = SessionKey(provider: providerID, providerSessionID: id)
            if excluded.contains(key) { continue }

            let backgroundAt = parentBackgroundAt[id]
            let latestTouch = max(item.candidate.facts.modifiedAt, backgroundAt ?? .distantPast)
            guard now.timeIntervalSince(latestTouch) <= livenessWindow else { continue }

            let cwd = tokenStore?.sessions[id]?.cwd
            if item.unchanged {
                sessions.append(
                    ObservedSession(
                        key: key,
                        pid: nil,
                        processStartTimeMicros: nil,
                        cwd: cwd,
                        workspaceRoot: cwd,
                        startedAt: item.startedAt,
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
            if let signal = item.outcome?.signal {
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
                    startedAt: item.startedAt,
                    phase: phase,
                    phaseAt: phaseAt,
                    transcriptAdvancedAt: item.candidate.facts.modifiedAt,
                    transcriptSize: item.candidate.facts.size,
                    basis: basis,
                    backgroundActivityAt: backgroundAt))
        }

        return ScanResult(
            sessions: sessions,
            excludedSessions: excluded,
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

extension AntigravityLocalSource: UsageReportingSource {
    public func scanUsage(now: Date, previous: UsageLedger) -> UsageScanResult {
        let quota =
            fileSystem.readSmallFile(
                AntigravityQuotaFile.url(home: home), AntigravityQuotaFile.maxBytes
            )
            .flatMap(AntigravityQuotaFile.decode)
        let quotaWindows = quota.map { AntigravityQuotaFile.usageWindows(from: $0, now: now) } ?? []
        let quotaObservedAt = quotaWindows.isEmpty ? nil : quota?.observedDate

        let tokenStore =
            fileSystem.readSmallFile(
                AntigravityQuotaFile.sessionUsageURL(home: home),
                AntigravityQuotaFile.maxSessionStoreBytes
            )
            .flatMap(AntigravityQuotaFile.decodeSessionStore)

        let scanResult = scan(now: now, previous: [:])
        guard scanResult.rosterReadable || !quotaWindows.isEmpty || tokenStore != nil else {
            return UsageScanResult(sourceReadable: false)
        }

        var samples: [String: SessionUsageSample] = [:]
        for session in scanResult.sessions {
            let id = session.key.providerSessionID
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
            samples[session.key.storageKey] = SessionUsageSample(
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
