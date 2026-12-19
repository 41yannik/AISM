import Foundation
import DomainCore

/// Drives the local sources and feeds their diff into the store.
///
/// It takes closures rather than a `SessionStore`, and that is deliberate:
/// `stateStream` has exactly one consumer (the UI model), so a second
/// subscriber would silently steal states from it. The type signature makes
/// that mistake impossible rather than merely discouraged.
public final class LocalSourceDriver: @unchecked Sendable {

    public struct Snapshot: Sendable {
        public var known: Set<String>
        public var ended: Set<String>
        /// Keys whose stored record has a process identity. The scanner's
        /// unbound end paths skip them (see `LocalSourceScanner.diff`).
        public var identified: Set<String>

        public init(known: Set<String>, ended: Set<String>, identified: Set<String> = []) {
            self.known = known
            self.ended = ended
            self.identified = identified
        }
    }

    private let lock = NSLock()
    private let sources: [any LocalSessionSource]
    private let policy: LocalSourcePolicy
    private let providerHome: URL
    private let snapshot: @Sendable () async -> Snapshot
    private let apply: @Sendable (SessionEvent) async -> Void
    private let publishUsage: @Sendable ([String: SessionUsageSample]) -> Void
    private let now: @Sendable () -> Date

    private var ledger = ObservationLedger.empty
    private var usageLedger = UsageLedger.empty
    private var lastDiagnostics = LocalSourceDiagnostics()
    private var lastScanHadReadableRoster = false
    private var polling = false

    public init(
        sources: [any LocalSessionSource],
        policy: LocalSourcePolicy = .init(),
        providerHome: URL = FileManager.default.homeDirectoryForCurrentUser,
        snapshot: @escaping @Sendable () async -> Snapshot,
        apply: @escaping @Sendable (SessionEvent) async -> Void,
        publishUsage: @escaping @Sendable ([String: SessionUsageSample]) -> Void = { _ in },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.sources = sources
        self.policy = policy
        self.providerHome = providerHome
        self.snapshot = snapshot
        self.apply = apply
        self.publishUsage = publishUsage
        self.now = now
    }

    /// One scan-and-apply cycle. Re-entrant calls are dropped rather than
    /// queued. Returns false when another scan is in flight, so the caller
    /// cannot mistake stale diagnostics for the result of a completed scan.
    @discardableResult
    public func poll() async -> Bool {
        let shouldRun: Bool = lock.withLock {
            guard !polling else { return false }
            polling = true
            return true
        }
        guard shouldRun else { return false }
        defer { lock.withLock { polling = false } }

        let stamp = now()
        let current = await snapshot()
        let previous = lock.withLock { ledger }
        let knownFacts = previous.entries.compactMapValues(\.lastFacts)
        var preparedUsage: [Int: (UsageLedger) -> UsageScanResult] = [:]
        let results = sources.enumerated().map { index, source in
            if let sharedSource = source as? any PollUsageReportingSource {
                let scan = sharedSource.scanForPoll(now: stamp, previous: knownFacts)
                preparedUsage[index] = scan.usage
                return (providerID: source.providerID, result: scan.status)
            }
            return (providerID: source.providerID, result: source.scan(now: stamp, previous: knownFacts))
        }

        let output = LocalSourceScanner.diff(
            previous: previous, results: results,
            knownKeys: current.known, endedKeys: current.ended,
            identifiedKeys: current.identified,
            now: stamp, policy: policy)

        lock.withLock {
            ledger = output.ledger
            lastDiagnostics = output.diagnostics
            lastScanHadReadableRoster = results.contains { $0.result.rosterReadable }
        }
        for event in output.events { await apply(event) }

        // Usage is derived display data, never session truth: it is scanned
        // on the same clock but published on its own channel and never
        // touches the store (ADR-020).
        let usage = scanUsage(
            stamp: stamp, previous: lock.withLock { usageLedger }, prepared: preparedUsage)
        lock.withLock { usageLedger = usage.ledger }
        publishUsage(usage.samples)
        return true
    }

    /// One usage round over every conforming source. Each source returns the
    /// accumulators for the sessions it still sees; this merge replaces its
    /// provider's keys wholesale, which retires disappeared sessions without
    /// extra bookkeeping. The result is bounded deterministically.
    private func scanUsage(
        stamp: Date,
        previous: UsageLedger,
        prepared: [Int: (UsageLedger) -> UsageScanResult]
    ) -> (samples: [String: SessionUsageSample], ledger: UsageLedger) {
        var samples: [String: SessionUsageSample] = [:]
        var entries = previous.entries
        for (index, source) in sources.enumerated() {
            guard let usageSource = source as? any UsageReportingSource else { continue }
            let output = prepared[index]?(previous) ?? usageSource.scanUsage(now: stamp, previous: previous)
            if !output.sourceReadable { continue }
            samples.merge(output.samples) { _, new in new }
            let prefix = usageSource.providerID + "#"
            for key in entries.keys where key.hasPrefix(prefix) {
                entries.removeValue(forKey: key)
            }
            entries.merge(output.accumulators) { _, new in new }
        }
        if entries.count > UsageLedger.maxEntries {
            for key in entries.keys.sorted().dropFirst(UsageLedger.maxEntries) {
                entries.removeValue(forKey: key)
            }
        }
        // Failed sources left their previous accumulators in place; reconstruct
        // samples so a full snapshot replace on the UI side does not blank them.
        for (key, acc) in entries where samples[key] == nil {
            guard
                acc.totalsByModel.values.contains(where: { !$0.isEmpty })
                    || !acc.windows.isEmpty
            else { continue }
            samples[key] = SessionUsageSample(
                totalsByModel: acc.totalsByModel,
                scope: acc.scope,
                derivedAccountMode: acc.derivedAccountMode,
                windows: acc.windows,
                totalsIncomplete: acc.totalsIncomplete,
                quotaObservedAt: acc.lastQuotaAt,
                observedAt: acc.lastUsageAt ?? stamp)
        }
        return (samples, UsageLedger(entries: entries))
    }

    public func diagnostics() -> LocalSourceDiagnostics {
        lock.withLock { lastDiagnostics }
    }

    /// True while at least one session is being observed. The pump must keep a
    /// slow tick running in that case: a transcript write is not guaranteed to
    /// surface as a vnode event on any directory we watch, so watchers alone
    /// are an optimisation, never the only clock.
    public var hasObservedSessions: Bool {
        lock.withLock { !ledger.entries.isEmpty }
    }

    /// True when the last scan found at least one readable roster, even an
    /// empty one. A new session can appear there at any time, and its first
    /// transcript write may sit too deep below the watched roots to raise a
    /// vnode event, so the pump keeps a slow tick while this holds.
    public var hasReadableRoster: Bool {
        lock.withLock { lastScanHadReadableRoster }
    }

    /// True while a permission request is standing unanswered. A session
    /// waiting on a person writes nothing at all, so the pump would otherwise
    /// drop to its slow tier exactly when the dwell threshold and its refresh
    /// need a punctual clock.
    public var hasPendingPermissionDeadline: Bool {
        lock.withLock { ledger.entries.values.contains { $0.lastPhase == .awaitingUserPermission } }
    }

    /// Directories worth watching. Roots catch sessions appearing and
    /// disappearing; the per-session transcript directories catch the writes
    /// that happen inside them, which the roots never see.
    public func watchedDirectories(
        home: URL? = nil
    ) -> [URL] {
        let home = home ?? providerHome
        var urls: [URL] = []
        if sources.contains(where: { $0.providerID == "claude-code" }) {
            urls.append(home.appendingPathComponent(".claude/sessions"))
            urls.append(home.appendingPathComponent(".claude/projects"))
            let projects = home.appendingPathComponent(".claude/projects")
            for cwd in observedWorkingDirectories() {
                urls.append(
                    projects.appendingPathComponent(
                        ClaudeCodeLocalSource.slug(for: cwd)))
            }
        }
        if sources.contains(where: { $0.providerID == "codex" }) {
            urls.append(home.appendingPathComponent(".codex/sessions"))
        }
        if sources.contains(where: { $0.providerID == "kimi-code" }) {
            urls.append(home.appendingPathComponent(".kimi-code"))
            // The wire logs sit two levels below this, one directory per
            // session. Watching the parent catches sessions appearing; the
            // writes inside them are the slow tick's job, exactly as for Codex.
            urls.append(home.appendingPathComponent(".kimi-code/sessions"))
        }
        if sources.contains(where: { $0.providerID == "grok" }) {
            urls.append(home.appendingPathComponent(".grok"))
        }
        if sources.contains(where: { $0.providerID == "qwen-code" }) {
            // Transcripts sit at `projects/<slug>/chats/<id>.jsonl`. The root
            // catches projects appearing; the writes below it are the slow
            // tick's job, as for Codex and Kimi.
            urls.append(home.appendingPathComponent(".qwen/projects"))
        }
        if sources.contains(where: { $0.providerID == "antigravity" }) {
            urls.append(contentsOf: AntigravityLocalSource.brainDirectories(home: home))
        }
        for member in AIProviderCatalog.openCodeFamily
        where sources.contains(where: { $0.providerID == member.providerID }) {
            urls.append(
                OpenCodeSessionLabelReader.databaseURL(home: home, member: member)
                    .deletingLastPathComponent())
        }
        return urls
    }

    private func observedWorkingDirectories() -> Set<String> {
        lock.withLock { Set(ledger.entries.values.compactMap(\.lastCwd)) }
    }
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock(); defer { unlock() }
        return body()
    }
}
