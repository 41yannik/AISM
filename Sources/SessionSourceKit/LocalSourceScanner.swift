import Foundation
import DomainCore

public struct LedgerEntry: Equatable, Sendable {
    public var lastPhase: TurnPhase
    public var lastPhaseAt: Date
    /// Frozen at first sight. `cwd` follows the agent into subdirectories;
    /// this does not, which is what keeps window correlation and the visible
    /// project name stable across a `cd` (FUNC-001).
    public var workspaceRoot: String?
    public var lastCwd: String?
    /// Size and mtime of the transcript at the last scan, so an unchanged file
    /// can be skipped entirely instead of re-read and re-parsed.
    public var lastFacts: FileFacts?
    public var lastHeartbeatAt: Date?
    public var processIdentity: ProcessIdentity?
    public var processTree: [Int32]
    /// When the key first vanished from a readable provider roster. Cleared
    /// on reappearance. Used for roster-missing grace before processMissing.
    public var disappearedSince: Date?
    /// `phaseAt` of the permission request already announced, so one request
    /// is announced once. A NEW request carries a different timestamp and is
    /// therefore announced again. Cleared by every other phase.
    public var awaitingAnnouncedFor: Date?
    /// The sub-agent mtime already emitted as `.localBackgroundActive`, so an
    /// unchanged mtime is never re-announced.
    public var lastBackgroundActivityAt: Date?
    /// Cadence clock for background re-emission, so continuous appends cost
    /// one state write per `heartbeatInterval`, not one per scan tick.
    public var lastBackgroundEmitAt: Date?
    /// The `unreadableSince` instant for which this unbound entry was already
    /// marked stale because its provider's roster stayed unreadable. "Once" is
    /// tracked here, not through event-ID deduplication. Cleared implicitly
    /// when the entry is rebuilt from a fresh observation.
    public var rosterUnreadableStaleAt: Date?
    /// The model identity last sent as its own event, so an unchanged model
    /// is announced once per assistant record, and a switch is announced even
    /// when the turn phase did not change between two scans.
    public var lastModelIdentity: ModelIdentity?
    /// Timestamp of the assistant record `lastModelIdentity` was sent for. A
    /// newer record with the same model is sent again, so this sensor takes
    /// the fact back after another sensor (a hook) confirmed it in between.
    public var lastModelObservedAt: Date?

    public init(
        lastPhase: TurnPhase, lastPhaseAt: Date, workspaceRoot: String?,
        lastCwd: String?, lastFacts: FileFacts?, lastHeartbeatAt: Date?,
        processIdentity: ProcessIdentity? = nil,
        processTree: [Int32] = [],
        disappearedSince: Date? = nil,
        awaitingAnnouncedFor: Date? = nil,
        lastBackgroundActivityAt: Date? = nil,
        lastBackgroundEmitAt: Date? = nil,
        rosterUnreadableStaleAt: Date? = nil,
        lastModelIdentity: ModelIdentity? = nil,
        lastModelObservedAt: Date? = nil
    ) {
        self.lastPhase = lastPhase
        self.lastPhaseAt = lastPhaseAt
        self.workspaceRoot = workspaceRoot
        self.lastCwd = lastCwd
        self.lastFacts = lastFacts
        self.lastHeartbeatAt = lastHeartbeatAt
        self.processIdentity = processIdentity
        self.processTree = processTree
        self.disappearedSince = disappearedSince
        self.awaitingAnnouncedFor = awaitingAnnouncedFor
        self.lastBackgroundActivityAt = lastBackgroundActivityAt
        self.lastBackgroundEmitAt = lastBackgroundEmitAt
        self.rosterUnreadableStaleAt = rosterUnreadableStaleAt
        self.lastModelIdentity = lastModelIdentity
        self.lastModelObservedAt = lastModelObservedAt
    }
}

/// An unbound key that the scanner reported `processMissing` on kernel
/// evidence (its provider's readable roster still listed it with a PID the
/// kernel does not run, or removed it after that process died). The state end
/// follows `authoritativeAbsenceToEnded` after the kernel evidence unless the
/// key reappears first.
public struct PendingKernelEnd: Equatable, Sendable {
    /// Emission instant of the `processMissing` event; the end event is
    /// stamped with the same instant so newer liveness evidence outranks it.
    public var missingEmittedAt: Date
    /// First scan with kernel evidence. Equals `missingEmittedAt` unless the
    /// process died after the mark (late evidence); the grace runs from here.
    public var kernelEvidenceAt: Date

    public init(missingEmittedAt: Date, kernelEvidenceAt: Date? = nil) {
        self.missingEmittedAt = missingEmittedAt
        self.kernelEvidenceAt = kernelEvidenceAt ?? missingEmittedAt
    }
}

/// In-memory only. Never persisted: `state.json` carries `SessionRecordV3`,
/// the ledger lives for one process lifetime inside `LocalSourceDriver`.
public struct ObservationLedger: Equatable, Sendable {
    public var entries: [String: LedgerEntry]
    /// FIFO for the next poll. Contains only keys skipped by the last scan.
    var deferredKeys: [String] = []
    /// Unbound keys with a kernel-confirmed `processMissing` whose state end is
    /// still owed. Keyed by `SessionKey.storageKey`.
    public var pendingKernelEnds: [String: PendingKernelEnd]
    /// Unbound keys of an authoritative roster that went `processMissing`
    /// without kernel evidence (removed while their process still ran), with
    /// the mark's instant. Kept for `lateKernelEvidenceWindow` so a process
    /// death that follows the removal can still start the kernel end.
    public var awaitingKernelEvidence: [String: Date]
    /// First scan instant at which a provider's roster was unreadable for a
    /// reason other than its size cap. Absent while the roster is readable.
    public var unreadableSince: [String: Date]

    public init(
        entries: [String: LedgerEntry] = [:],
        pendingKernelEnds: [String: PendingKernelEnd] = [:],
        awaitingKernelEvidence: [String: Date] = [:],
        unreadableSince: [String: Date] = [:]
    ) {
        self.entries = entries
        self.pendingKernelEnds = pendingKernelEnds
        self.awaitingKernelEvidence = awaitingKernelEvidence
        self.unreadableSince = unreadableSince
    }

    public static let empty = ObservationLedger()
}

public struct LocalSourcePolicy: Equatable, Sendable {
    /// How often an unchanged active session re-confirms its freshness. The
    /// projector's localStore decay window is 1.5x this, so a missing
    /// heartbeat is itself information.
    public var heartbeatInterval: TimeInterval
    public var maxSessionsPerScan: Int
    /// Grace after a key vanishes from a readable provider roster before
    /// emitting processMissing (aligns with process probe grace).
    public var rosterMissingToStale: TimeInterval
    /// How long an unanswered permission request must stand before it is
    /// reported. This is the line between an auto-approval and a person.
    ///
    /// Calibrated on the full local Grok corpus, 2958 resolutions carrying
    /// `wait_ms`: p50 = 0 ms, p90 = 14 ms, p99 = 1452 ms, max = 23408 ms.
    /// 98.95 % resolve under 500 ms and never reach this threshold. At 3 s,
    /// 15 of 2958 (0.51 %) are reported, and those are exactly the ones where
    /// somebody actually waited. Bounded below by the 1 s local scan tick,
    /// above by usefulness: at 5 s only 5 of the real waits survive.
    public var permissionDwell: TimeInterval
    /// How often a standing permission wait is restated. Must exceed the
    /// reducer's `hookFreshness` (10 s), or G3 could suppress every write and
    /// the row would decay to "uncertain" while the prompt is still open.
    public var permissionRefreshInterval: TimeInterval
    /// Distance from a kernel-confirmed `processMissing` on an unbound record
    /// to its state end. Deliberately equal to the lifecycle policy's
    /// `staleToEndedByReconciliation` (5 min): an unbound record whose
    /// provider roster still lists a PID the kernel does not run travels the
    /// same distance a bound record travels after a failed probe.
    public var authoritativeAbsenceToEnded: TimeInterval
    /// Providers whose roster is their own statement of which sessions exist,
    /// so a roster that stays unreadable is a loss of the observation channel
    /// for their unbound records. Recency-based indexes (Codex, Kimi, Qwen)
    /// are not in this set and keep today's behaviour unchanged.
    public var authoritativeRosterProviders: Set<String>

    public init(
        heartbeatInterval: TimeInterval = 60,
        maxSessionsPerScan: Int = 64,
        rosterMissingToStale: TimeInterval = 60,
        permissionDwell: TimeInterval = 3,
        permissionRefreshInterval: TimeInterval = 15,
        authoritativeAbsenceToEnded: TimeInterval = 5 * 60,
        authoritativeRosterProviders: Set<String> = ["grok"]
    ) {
        self.heartbeatInterval = heartbeatInterval
        self.maxSessionsPerScan = maxSessionsPerScan
        self.rosterMissingToStale = rosterMissingToStale
        self.permissionDwell = permissionDwell
        self.permissionRefreshInterval = permissionRefreshInterval
        self.authoritativeAbsenceToEnded = authoritativeAbsenceToEnded
        self.authoritativeRosterProviders = authoritativeRosterProviders
    }
}

public struct LocalSourceDiagnostics: Equatable, Sendable {
    public var observedSessions: Int
    public var emittedEvents: Int
    public var unreadableSources: Int
    /// Sessions that were observed but dropped by `maxSessionsPerScan`. They
    /// stay counted as present: the cap bounds what is shown, it is never
    /// evidence that a session is gone.
    public var cappedSessions: Int
    public var perSource: [String: SourceDiagnostics]

    public init(
        observedSessions: Int = 0, emittedEvents: Int = 0,
        unreadableSources: Int = 0, cappedSessions: Int = 0,
        perSource: [String: SourceDiagnostics] = [:]
    ) {
        self.observedSessions = observedSessions
        self.emittedEvents = emittedEvents
        self.unreadableSources = unreadableSources
        self.cappedSessions = cappedSessions
        self.perSource = perSource
    }
}

/// Turns observations into events, deterministically.
///
/// Same inputs produce the same array in the same order, so the whole
/// behaviour is a table test. Event ids are derived from the observation
/// rather than random, which makes a re-emitted identical observation free:
/// `MonitorState.recentEventIDs` deduplicates it without a state write.
public enum LocalSourceScanner {
    /// How long a removed-while-running unbound key waits for late kernel
    /// evidence. Equal to the Grok adapter's roster-process memory retention:
    /// past it the adapter cannot report the death anyway. Bookkeeping bound,
    /// not a liveness clock.
    public static let lateKernelEvidenceWindow: TimeInterval = GrokRosterProcessMemory.retention

    public struct Output: Sendable {
        public var events: [SessionEvent]
        public var ledger: ObservationLedger
        public var diagnostics: LocalSourceDiagnostics
    }

    /// - Parameter identifiedKeys: storage keys whose stored record carries a
    ///   process identity (from a hook, a probe or an earlier binding). The
    ///   unbound end paths never touch them: a local roster statement is
    ///   weaker than that identity and the process probe arbitrates (rule 4).
    public static func diff(
        previous: ObservationLedger,
        results: [(providerID: String, result: ScanResult)],
        knownKeys: Set<String>,
        endedKeys: Set<String>,
        identifiedKeys: Set<String> = [],
        now: Date,
        policy: LocalSourcePolicy = .init()
    ) -> Output {
        var ledger = ObservationLedger()
        var events: [SessionEvent] = []
        var diagnostics = LocalSourceDiagnostics()
        var readableProviders = Set<String>()
        var excludedByStorageKey: [String: SessionKey] = [:]
        // Keys whose roster-attributed process the kernel no longer runs, per
        // readable roster: listed with a dead PID (`processGoneSessions`) or
        // removed after the last-listed PID generation died
        // (`removedProcessGoneSessions`). Both are kernel evidence.
        var kernelGoneKeys = Set<String>()
        var deferredBySource = Set<String>()

        // Everything the readable rosters actually listed. This is the set that
        // answers "does this session still exist"; the display cap below must
        // never feed that question.
        let allObserved =
            results
            .flatMap { entry -> [ObservedSession] in
                diagnostics.perSource[entry.providerID] = entry.result.diagnostics
                if entry.result.rosterReadable {
                    readableProviders.insert(entry.providerID)
                    for key in entry.result.deferredSessions where key.provider == entry.providerID {
                        deferredBySource.insert(key.storageKey)
                    }
                    for key in entry.result.excludedSessions where key.provider == entry.providerID {
                        excludedByStorageKey[key.storageKey] = key
                    }
                    for key in entry.result.processGoneSessions.union(entry.result.removedProcessGoneSessions)
                    where key.provider == entry.providerID {
                        kernelGoneKeys.insert(key.storageKey)
                    }
                } else {
                    diagnostics.unreadableSources += 1
                    // A roster that is its provider's own statement of which
                    // sessions exist has gone dark. Start (or continue) the
                    // clock; a roster that is merely over its size cap is not
                    // dark, the sessions are presumably still listed in it.
                    if !entry.result.rosterOversized,
                        policy.authoritativeRosterProviders.contains(entry.providerID)
                    {
                        ledger.unreadableSince[entry.providerID] =
                            previous.unreadableSince[entry.providerID] ?? now
                    }
                }
                return entry.result.sessions
            }
            .filter { excludedByStorageKey[$0.key.storageKey] == nil }

        let eligible = allObserved.filter { !endedKeys.contains($0.key.storageKey) }
        let observed = select(
            eligible, limit: max(0, policy.maxSessionsPerScan),
            previous: previous, ledger: &ledger)
        diagnostics.observedSessions = observed.count
        diagnostics.cappedSessions = eligible.count - observed.count

        // A provider-declared internal child is not a temporarily missing root.
        // Retire an older persisted/ledger row immediately through the same
        // ordered event path as every other state mutation. Never create a
        // closed record for a child that AISM had not exposed before.
        for storageKey in excludedByStorageKey.keys.sorted()
        where !endedKeys.contains(storageKey)
            && (knownKeys.contains(storageKey) || previous.entries[storageKey] != nil)
        {
            guard let key = excludedByStorageKey[storageKey] else { continue }
            events.append(
                SessionEvent(
                    eventID: deterministicID(storageKey, "internalChild", now),
                    schemaVersion: 1,
                    source: .localStore,
                    observedAt: now,
                    receivedAt: now,
                    observation: SessionObservation(key: key),
                    kind: .endedByReconciliation))
        }

        for session in observed {
            let eventCountBeforeSession = events.count
            let storageKey = session.key.storageKey
            let existing = previous.entries[storageKey]
            // Frozen at first sight and carried forward forever after.
            let workspaceRoot = existing?.workspaceRoot ?? session.workspaceRoot ?? session.cwd

            // An unchanged transcript carries its previous phase forward: the
            // adapter deliberately did not re-read it, so `.indeterminate` here
            // means "unknown to this scan", not "the turn ended".
            let phase =
                session.basis == .unchanged
                ? (existing?.lastPhase ?? session.phase) : session.phase
            let rawPhaseAt =
                session.basis == .unchanged
                ? (existing?.lastPhaseAt ?? session.phaseAt) : session.phaseAt
            let phaseAt = min(rawPhaseAt, now)
            let processIdentity = session.pid.flatMap { pid in
                session.processStartTimeMicros.map {
                    ProcessIdentity(pid: pid, startTimeMicros: $0)
                }
            }
            let processTree =
                session.processTree.isEmpty
                ? (session.pid.map { [$0] } ?? [])
                : session.processTree

            var entry = LedgerEntry(
                lastPhase: phase,
                lastPhaseAt: phaseAt,
                workspaceRoot: workspaceRoot,
                // Same reasoning as the phase above: a source that skipped the
                // read reports no cwd, which means "not looked at", not "gone".
                lastCwd: session.cwd ?? existing?.lastCwd,
                lastFacts: session.transcriptAdvancedAt.flatMap { modified in
                    session.transcriptSize.map { FileFacts(size: $0, modifiedAt: modified) }
                },
                lastHeartbeatAt: existing?.lastHeartbeatAt,
                processIdentity: processIdentity,
                processTree: processTree)

            let isNew = existing == nil && !knownKeys.contains(storageKey)
            // A process locator can become available after the session record
            // already exists (notably after upgrading from recency-only Codex
            // tracking). Emit one stable metadata event so the exact PID/tree
            // reaches persisted state even when the turn phase itself did not
            // change. The process-start identity makes this idempotent across
            // app restarts.
            if !isNew,
                let processIdentity,
                existing?.processIdentity != processIdentity
                    || existing?.processTree != processTree
            {
                var processEvent = event(
                    .metadataOnly, session, at: now, receivedAt: now,
                    workspaceRoot: workspaceRoot)
                let tree = processTree.map(String.init).joined(separator: ".")
                processEvent.eventID = [
                    "local", storageKey, "process",
                    String(processIdentity.pid),
                    String(processIdentity.startTimeMicros),
                    tree,
                ].joined(separator: ":")
                events.append(processEvent)
            }

            if isNew {
                events.append(
                    event(
                        .localSessionObserved, session,
                        at: session.startedAt ?? phaseAt,
                        receivedAt: now,
                        workspaceRoot: workspaceRoot))
            }

            // Compare on what the phase MEANS, not on the phase itself.
            // Within one turn a session oscillates toolRunning <-> modelCall-
            // InFlight every few seconds; both mean "working", so treating each
            // switch as a change produced an event, a state write, a disk
            // persist and a UI recompute several times per second for nothing.
            let phaseChanged =
                existing.map {
                    $0.lastPhase.isActive != phase.isActive
                        || ($0.lastPhase == .turnFinished) != (phase == .turnFinished)
                        || ($0.lastPhase == .sessionLimitReached)
                            != (phase == .sessionLimitReached)
                        || ($0.lastPhase == .interrupted) != (phase == .interrupted)
                        || ($0.lastPhase == .awaitingUserPermission)
                            != (phase == .awaitingUserPermission)
                } ?? true
            switch phase {
            case .toolRunning, .modelCallInFlight:
                if phaseChanged || isNew {
                    events.append(
                        event(
                            .localTurnActive, session, at: phaseAt, receivedAt: now,
                            workspaceRoot: workspaceRoot))
                    entry.lastHeartbeatAt = phaseAt
                } else if let advanced = session.transcriptAdvancedAt,
                    now.timeIntervalSince(entry.lastHeartbeatAt ?? .distantPast)
                        >= policy.heartbeatInterval
                {
                    // The turn is still running. Re-confirm its FRESHNESS
                    // without touching its value, so a long turn cannot decay
                    // into "uncertain" while it is demonstrably working.
                    events.append(
                        event(
                            .localHeartbeat, session, at: advanced, receivedAt: now,
                            workspaceRoot: workspaceRoot))
                    entry.lastHeartbeatAt = now
                }
                if session.key.provider == "codex", let processIdentity,
                    processIdentity.pid > 0, processIdentity.startTimeMicros > 0,
                    let advanced = session.transcriptAdvancedAt,
                    now.timeIntervalSince(advanced) >= policy.heartbeatInterval,
                    phaseChanged || isNew
                        || now.timeIntervalSince(existing?.lastHeartbeatAt ?? .distantPast)
                            >= policy.heartbeatInterval
                {
                    // The holder is verified against the exact rollout each
                    // scan. An old transcript cannot confirm current activity.
                    // Emit presence separately, on the same bounded cadence.
                    var presence = event(.metadataOnly, session, at: now, receivedAt: now, workspaceRoot: workspaceRoot)
                    presence.sensorID = .verifiedOpenRollout
                    presence.eventID = deterministicID(storageKey, "open-rollout", now)
                    events.append(presence)
                    entry.lastHeartbeatAt = now
                }
            case .turnFinished:
                if phaseChanged || isNew {
                    events.append(
                        event(
                            .localTurnIdle, session, at: phaseAt, receivedAt: now,
                            workspaceRoot: workspaceRoot))
                    entry.lastHeartbeatAt = phaseAt
                } else if now.timeIntervalSince(entry.lastHeartbeatAt ?? .distantPast)
                    >= policy.heartbeatInterval
                {
                    // Still on the provider roster after the turn finished.
                    // Re-stamp local evidence with NOW so an expired terminal
                    // hook error cannot keep the row painted as error while
                    // the file still says finished. Without this the local
                    // slot ages out after 90 s and never refreshes. This is
                    // status freshness only: the reducer preserves established
                    // process loss until a stronger liveness source confirms it.
                    events.append(
                        event(
                            .localTurnIdle, session, at: now, receivedAt: now,
                            workspaceRoot: workspaceRoot))
                    entry.lastHeartbeatAt = now
                }
            case .sessionLimitReached, .interrupted:
                let kind: EventKind =
                    phase == .interrupted ? .localTurnInterrupted : .localTurnLimitReached
                if phaseChanged || isNew {
                    events.append(
                        event(
                            kind, session, at: phaseAt, receivedAt: now,
                            workspaceRoot: workspaceRoot))
                    entry.lastHeartbeatAt = phaseAt
                } else if now.timeIntervalSince(entry.lastHeartbeatAt ?? .distantPast)
                    >= policy.heartbeatInterval
                {
                    // The limit remains actionable as long as the provider
                    // reports it, so keep this structural status fresh just
                    // like a finished local turn.
                    events.append(
                        event(
                            kind, session, at: now, receivedAt: now,
                            workspaceRoot: workspaceRoot))
                    entry.lastHeartbeatAt = now
                }
            case .awaitingUserPermission:
                // The phase is a fact about the file; whether it is worth
                // showing is a question of dwell time. Below the threshold the
                // scan stays silent, which is what keeps an auto-approval of a
                // few milliseconds from ever reaching a person's eyes.
                guard now.timeIntervalSince(phaseAt) >= policy.permissionDwell else { break }
                if existing?.awaitingAnnouncedFor != phaseAt {
                    // Stamped with the REQUEST time, not now: the panel then
                    // says "waiting for 3 s" instead of restarting the clock.
                    events.append(
                        event(
                            .localTurnAwaitingPermission, session, at: phaseAt, receivedAt: now,
                            workspaceRoot: workspaceRoot))
                    entry.awaitingAnnouncedFor = phaseAt
                    entry.lastHeartbeatAt = now
                } else {
                    entry.awaitingAnnouncedFor = phaseAt
                    if now.timeIntervalSince(entry.lastHeartbeatAt ?? .distantPast)
                        >= policy.permissionRefreshInterval
                    {
                        // A prompt nobody answers produces no further writes,
                        // so without this the local slot ages out after 90 s
                        // and the row falls back to "unclear" while the prompt
                        // is still sitting there.
                        events.append(
                            event(
                                .localTurnAwaitingPermission, session, at: now, receivedAt: now,
                                workspaceRoot: workspaceRoot))
                        entry.lastHeartbeatAt = now
                    }
                }
            case .userTurnStarted, .indeterminate:
                break
            }

            if !isNew, events.count == eventCountBeforeSession,
                let cwd = session.cwd, existing?.lastCwd != cwd
            {
                events.append(
                    event(
                        .metadataOnly, session, at: now, receivedAt: now,
                        workspaceRoot: workspaceRoot))
            }

            // The model is a fact as of the assistant record it came from, so
            // it travels on its own event observed at that record's time,
            // never on a status event whose time belongs to a newer user or
            // tool record. It is received at the scan time: the reducer only
            // takes exact model evidence delivered within
            // `authoritativeFreshness`, so a record from minutes ago found at
            // app start stays out. Sent when the model differs from the last
            // one sent (a `/model` switch whose fast turn left the phase
            // unchanged) or comes from a newer assistant record (this sensor
            // re-owns the fact after a hook confirmed it in between, so a later
            // local switch is not a cross-sensor conflict).
            entry.lastModelIdentity = existing?.lastModelIdentity
            entry.lastModelObservedAt = existing?.lastModelObservedAt
            if let model = session.modelIdentity,
                let rawModelAt = session.modelObservedAt
            {
                let modelAt = min(rawModelAt, now)
                if entry.lastModelIdentity != model
                    || (entry.lastModelObservedAt.map { modelAt > $0 } ?? true)
                {
                    var modelEvent = event(
                        .metadataOnly, session, at: modelAt, receivedAt: now,
                        workspaceRoot: workspaceRoot)
                    modelEvent.eventID = deterministicID(storageKey, "model", modelAt)
                    modelEvent.observation.modelIdentity = model
                    events.append(modelEvent)
                    entry.lastModelIdentity = model
                    entry.lastModelObservedAt = modelAt
                }
            }

            // Background agent work is independent of the main turn phase, so
            // it is announced outside the phase switch. The event's stamp is
            // the sub-agent mtime itself, never `now`: the projection judges
            // freshness against `backgroundActiveWindow`, so an old mtime seen
            // at startup ages out instead of looking current. Emission is
            // capped at the heartbeat cadence; the emitted stamp only moves on
            // emission, so an append that arrived while the cadence gate was
            // closed is still announced when the gate opens.
            entry.lastBackgroundActivityAt = existing?.lastBackgroundActivityAt
            entry.lastBackgroundEmitAt = existing?.lastBackgroundEmitAt
            // A remembered stamp that sits impossibly far in the future (the
            // source rejects such files now, but a pre-fix run may have left
            // one) must not gate real appends as "older".
            let emittedStampIsBogus =
                entry.lastBackgroundActivityAt.map {
                    $0 > now.addingTimeInterval(ProjectionPolicy.backgroundClockSkewTolerance)
                } ?? false
            // Background shell holders (ADR-022) only count once the main
            // turn finished AND the holder was observed strictly after the
            // turn's own finish stamp. A foreground command also holds its
            // task-output file open while the turn is active; a holder
            // observed at or before `phaseAt` may be exactly that foreground
            // command, caught by a probe cache hit that still carries a
            // pre-finish observation time, and must not read as background
            // work (bug: a 5 s lsof cache could otherwise credit a holder
            // seen DURING the turn to a scan that ran just after it ended).
            let shellStamp =
                phase == .turnFinished
                ? session.backgroundShellObservedAt.flatMap { $0 > phaseAt ? $0 : nil }
                : nil
            let effectiveBackgroundAt: Date? = {
                switch (session.backgroundActivityAt, shellStamp) {
                case (nil, nil): return nil
                default:
                    return max(
                        session.backgroundActivityAt ?? .distantPast, shellStamp ?? .distantPast)
                }
            }()
            if let rawBackgroundAt = effectiveBackgroundAt {
                let backgroundAt = min(rawBackgroundAt, now)
                if emittedStampIsBogus
                    || (entry.lastBackgroundActivityAt.map({ backgroundAt > $0 }) ?? true),
                    entry.lastBackgroundEmitAt.map({
                        now.timeIntervalSince($0) >= policy.heartbeatInterval
                    }) ?? true
                {
                    events.append(
                        event(
                            .localBackgroundActive, session, at: backgroundAt, receivedAt: now,
                            workspaceRoot: workspaceRoot))
                    entry.lastBackgroundActivityAt = backgroundAt
                    entry.lastBackgroundEmitAt = now
                }
            }

            ledger.entries[storageKey] = entry
        }

        // A session dropped by `maxSessionsPerScan` is neither processed above
        // nor missing below, so without this it would silently lose its ledger
        // entry every scan: heartbeats, permission announcements and background
        // activity would all replay once it re-enters the cap. A roster hit
        // interrupts a prior absence even when the status read was deferred.
        let processedKeys = Set(observed.map(\.key.storageKey))
        let observedKeys = Set(allObserved.map(\.key.storageKey)).union(deferredBySource)
        for (storageKey, var entry) in previous.entries
        where !processedKeys.contains(storageKey)
            && observedKeys.contains(storageKey)
            && !endedKeys.contains(storageKey)
        {
            entry.disappearedSince = nil
            ledger.entries[storageKey] = entry
        }

        // Disappearance is only meaningful for a provider whose roster we could
        // actually read. An unreadable directory is not evidence of absence.
        // A short gap (roster churn, transient list lag) must not kill the
        // session: wait rosterMissingToStale before processMissing.
        // Built from the uncapped set on purpose: `maxSessionsPerScan` bounds
        // what is shown, it is not evidence of absence. Feeding the capped set
        // here would push a live session through processMissing and end it by
        // reconciliation.
        let stillObserved = observedKeys
        for (storageKey, var entry) in previous.entries
        where !stillObserved.contains(storageKey)
            && excludedByStorageKey[storageKey] == nil
            && !endedKeys.contains(storageKey)
        {
            let provider = storageKey.split(separator: "#").first.map(String.init)
            guard let provider, readableProviders.contains(provider) else {
                // Keep, decide later. One exception, for records that nothing
                // else can ever decide: an UNBOUND entry of an authoritative
                // roster that has been dark beyond the grace is marked stale
                // (recovery), once per dark period. Not an end, not absence:
                // the record says "could not verify" and the existing
                // unverifiable hide and end clocks run from the instant the
                // roster went dark. The mark is backdated to that instant, so
                // re-marking after a readable interlude is safe: the reducer
                // applies it only to a live record and never moves a clock
                // forward. A record the store has an identity for is left to
                // the probe.
                if let darkSince = provider.flatMap({ ledger.unreadableSince[$0] }),
                    entry.processIdentity == nil,
                    entry.rosterUnreadableStaleAt != darkSince,
                    knownKeys.contains(storageKey),
                    !identifiedKeys.contains(storageKey),
                    now.timeIntervalSince(darkSince) >= policy.rosterMissingToStale
                {
                    events.append(
                        SessionEvent(
                            eventID: deterministicID(storageKey, "rosterUnreadable", darkSince),
                            schemaVersion: 1, source: .localStore,
                            observedAt: darkSince, receivedAt: now,
                            observation: SessionObservation(key: key(from: storageKey)),
                            kind: .markStale(reason: "recovery")))
                    entry.rosterUnreadableStaleAt = darkSince
                }
                ledger.entries[storageKey] = entry
                continue
            }
            let since = entry.disappearedSince ?? now
            if entry.disappearedSince == nil {
                entry.disappearedSince = since
            }
            if now.timeIntervalSince(since) < policy.rosterMissingToStale {
                ledger.entries[storageKey] = entry
                continue
            }
            // Past grace: emit once and drop the entry so re-scans do not spam.
            events.append(
                SessionEvent(
                    eventID: deterministicID(storageKey, "processMissing", since),
                    schemaVersion: 1, source: .localStore, observedAt: now, receivedAt: now,
                    observation: SessionObservation(key: key(from: storageKey)),
                    kind: .processMissing))
            // An unbound record has no process the lifecycle rules could probe,
            // so this stale mark would otherwise wait the 4 h unverifiable
            // clock. When the kernel says the process the roster attributed to
            // the entry is gone (still listed with a dead PID, or removed after
            // its last-listed PID generation died), that is the same evidence
            // class a failed probe provides for a bound record, so the same
            // 5 min end follows. Roster removal alone, with that generation
            // still running or never recorded (cold start), carries no kernel
            // evidence and stays on the 4 h clock.
            if entry.processIdentity == nil,
                knownKeys.contains(storageKey),
                !identifiedKeys.contains(storageKey)
            {
                if kernelGoneKeys.contains(storageKey) {
                    ledger.pendingKernelEnds[storageKey] = PendingKernelEnd(missingEmittedAt: now)
                } else if policy.authoritativeRosterProviders.contains(provider) {
                    ledger.awaitingKernelEvidence[storageKey] = now
                }
            }
        }

        // Late kernel evidence: the roster removed the entry while its process
        // still ran, the mark above went out without kernel evidence, and the
        // process died afterwards. Same evidence, same 5 min end, counted from
        // the first scan that carries it; the end stays stamped with the
        // processMissing instant, so liveness evidence newer than the mark
        // still outranks it. Bounded by the adapter's memory retention, after
        // which the adapter can no longer report the death and the 4 h clock
        // stays the fallback. A dark roster keeps the entry undecided.
        for (storageKey, missingAt) in previous.awaitingKernelEvidence.sorted(by: { $0.key < $1.key }) {
            guard knownKeys.contains(storageKey),
                !endedKeys.contains(storageKey),
                !stillObserved.contains(storageKey),
                !identifiedKeys.contains(storageKey),
                ledger.entries[storageKey] == nil,
                now.timeIntervalSince(missingAt) <= Self.lateKernelEvidenceWindow
            else { continue }
            if kernelGoneKeys.contains(storageKey) {
                ledger.pendingKernelEnds[storageKey] = PendingKernelEnd(
                    missingEmittedAt: missingAt, kernelEvidenceAt: now)
            } else {
                ledger.awaitingKernelEvidence[storageKey] = missingAt
            }
        }

        // Owed kernel ends. Bookkeeping is bounded: a key that reappeared,
        // ended, left the store or gained an identity is dropped here, and the
        // end itself is emitted once and dropped. The end event carries the
        // processMissing instant as its observation time, so the reducer's
        // ordering guard discards it if newer liveness evidence arrived in
        // between (a snapshot race cannot end a revived record).
        for (storageKey, pending) in previous.pendingKernelEnds.sorted(by: { $0.key < $1.key }) {
            guard knownKeys.contains(storageKey),
                !endedKeys.contains(storageKey),
                !stillObserved.contains(storageKey),
                !identifiedKeys.contains(storageKey)
            else { continue }
            guard let provider = storageKey.split(separator: "#").first.map(String.init),
                readableProviders.contains(provider)
            else {
                // Roster dark right now: cannot tell whether the key is back.
                ledger.pendingKernelEnds[storageKey] = pending
                continue
            }
            guard now.timeIntervalSince(pending.kernelEvidenceAt) >= policy.authoritativeAbsenceToEnded else {
                ledger.pendingKernelEnds[storageKey] = pending
                continue
            }
            events.append(
                SessionEvent(
                    eventID: deterministicID(storageKey, "kernelGone", pending.missingEmittedAt),
                    schemaVersion: 1, source: .localStore,
                    observedAt: pending.missingEmittedAt, receivedAt: now,
                    observation: SessionObservation(key: key(from: storageKey)),
                    kind: .endedByReconciliation))
        }

        diagnostics.emittedEvents = events.count
        return Output(events: events, ledger: ledger, diagnostics: diagnostics)
    }

    // MARK: Helpers

    /// Reserve part of an overloaded poll for the oldest deferred keys.
    /// Fresh work can jump the queue without starving quieter sessions.
    private static func select(
        _ sessions: [ObservedSession], limit: Int,
        previous: ObservationLedger, ledger: inout ObservationLedger
    ) -> [ObservedSession] {
        func needsAttention(_ session: ObservedSession) -> Bool {
            let phase =
                session.basis == .unchanged
                ? previous.entries[session.key.storageKey]?.lastPhase ?? session.phase : session.phase
            return phase.isActive || phase == .awaitingUserPermission || phase == .userTurnStarted
        }

        let overloaded = sessions.count > limit
        let ranked = sessions.sorted { lhs, rhs in
            if overloaded && needsAttention(lhs) != needsAttention(rhs) {
                return needsAttention(lhs)
            }
            let left = recency(of: lhs)
            let right = recency(of: rhs)
            return left == right ? lhs.key.storageKey < rhs.key.storageKey : left > right
        }
        guard overloaded else { return ranked }

        let present = Set(ranked.map(\.key.storageKey))
        let waiting = previous.deferredKeys.filter { present.contains($0) }
        let reserved = Set(waiting.prefix(min(limit, max(1, limit / 4))))
        var remaining = limit - reserved.count
        var selected: [ObservedSession] = []
        var deferred: [String] = []
        for session in ranked {
            let key = session.key.storageKey
            if reserved.contains(key) {
                selected.append(session)
            } else if remaining > 0 {
                selected.append(session)
                remaining -= 1
            } else {
                deferred.append(key)
            }
        }
        let skipped = Set(deferred)
        let queued = Set(waiting)
        ledger.deferredKeys = waiting.filter { skipped.contains($0) } + deferred.filter { !queued.contains($0) }
        return selected
    }

    /// Most recent moment this session showed any sign of life. Used only to
    /// rank sessions against the display cap, never to decide liveness.
    // Includes the shell stamp unconditionally, unlike the gated emission
    // below: this only ranks which sessions keep a slot in the display cap,
    // not what the UI claims, so it does not need the carried-forward phase
    // that only exists per-session inside `diff`.
    private static func recency(of session: ObservedSession) -> Date {
        max(
            session.phaseAt,
            session.transcriptAdvancedAt ?? .distantPast,
            session.backgroundActivityAt ?? .distantPast,
            session.backgroundShellObservedAt ?? .distantPast)
    }

    private static func event(
        _ kind: EventKind, _ session: ObservedSession, at: Date,
        receivedAt: Date, workspaceRoot: String?
    ) -> SessionEvent {
        let observedAt = min(at, receivedAt)
        return SessionEvent(
            eventID: deterministicID(session.key.storageKey, tag(for: kind), observedAt),
            schemaVersion: 1,
            source: .localStore,
            observedAt: observedAt,
            receivedAt: receivedAt,
            observation: SessionObservation(
                key: session.key,
                cwd: session.cwd,
                workspaceRoot: workspaceRoot,
                tty: nil,
                parentPID: session.pid,
                processTree: session.processTree.isEmpty
                    ? (session.pid.map { [$0] } ?? [])
                    : session.processTree,
                processStartTimeMicros: session.processStartTimeMicros,
                startedAt: session.startedAt),
            kind: kind)
    }

    /// The tag separates the deterministic event IDs of different kinds emitted
    /// for the same session at the same instant. Deliberately exhaustive with
    /// no `default`: a new kind that silently fell through to "other" would
    /// collide with every other unnamed kind, and the store would deduplicate
    /// two genuinely different observations into one.
    static func tag(for kind: EventKind) -> String {
        switch kind {
        case .localSessionObserved: return "observed"
        case .localTurnActive: return "active"
        case .localTurnIdle: return "idle"
        case .localTurnLimitReached: return "limit"
        case .localTurnInterrupted: return "interrupt"
        case .localTurnAwaitingPermission: return "await"
        case .localHeartbeat: return "beat"
        case .localBackgroundActive: return "background"
        case .metadataOnly: return "meta"
        case .processMissing: return "missing"
        case .sessionStart, .userPromptSubmit, .notification, .stop, .stopFailure, .providerStatusUnknown,
            .turnInterrupted, .permissionResolved, .inputResolved, .toolCompleted,
            .sessionEnd, .markSeen, .markStale, .livenessConfirmed, .processUnconfirmed, .wake,
            .endedByReconciliation:
            // Not emitted through this table. `.markStale` and
            // `.endedByReconciliation` are emitted by `diff` with dedicated
            // ids (`internalChild`, `kernelGone`, `rosterUnreadable`). Listed
            // so the compiler, not a reviewer, is what notices the next kind.
            return "other"
        }
    }

    /// Deterministic by design: the same observation re-emitted produces the
    /// same id, so the store deduplicates it instead of writing state again.
    static func deterministicID(_ storageKey: String, _ tag: String, _ at: Date) -> String {
        "local:\(storageKey):\(tag):\(Int64((at.timeIntervalSince1970 * 1000).rounded()))"
    }

    private static func key(from storageKey: String) -> SessionKey {
        let parts = storageKey.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return SessionKey(provider: "", providerSessionID: storageKey)
        }
        return SessionKey(provider: String(parts[0]), providerSessionID: String(parts[1]))
    }
}
