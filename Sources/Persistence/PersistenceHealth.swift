import Foundation
import DomainCore

public enum PersistenceIssue: String, Equatable, Sendable {
    case permissionDenied, diskFull, encodingFailed, atomicReplaceFailed, migrationFailed, unknown
}

public enum PersistenceRecovery: String, Equatable, Sendable {
    case unreadableStateQuarantined
    case corruptStateQuarantined
    /// A newer AISM wrote the state file. It was moved aside byte for byte as
    /// `<stem>.newer-schema-v<N>-<uuid>.json`, not into a `corrupt-` file, and
    /// this build starts without the sessions it held. The raw value predates
    /// that distinction and stays for the diagnostics that already carry it.
    case newerSchemaQuarantined
    /// One or more sessions violated a per-session guard and were dropped;
    /// every other session in the file loaded normally. Distinct from the
    /// three cases above, which all mean the file itself is unusable.
    case invalidSessionsDropped
    /// The file held more than `SessionCapPolicy.maxSessions` valid sessions
    /// and the oldest ended or stale ones were evicted. Nothing was invalid,
    /// so telling the user "invalid sessions" here would overstate the damage
    /// and misname the cause.
    case sessionCapExceeded
    /// Both of the above in one load.
    case invalidSessionsDroppedAndSessionCapExceeded

    /// The recovery a repaired load reports, or nil when the repair cost no
    /// session (a sanitized model label is not a recovery).
    public static func forRepair(
        droppedSessionKeys dropped: [String], cappedSessionKeys capped: [String]
    ) -> PersistenceRecovery? {
        switch (dropped.isEmpty, capped.isEmpty) {
        case (true, true): return nil
        case (false, true): return .invalidSessionsDropped
        case (true, false): return .sessionCapExceeded
        case (false, false): return .invalidSessionsDroppedAndSessionCapExceeded
        }
    }
}

public enum WriterLoadResult: Equatable, Sendable {
    case none
    case loaded(MonitorState)
    /// Loaded after a repair: sessions dropped, session metadata sanitized,
    /// sessions evicted for the cap, or any combination. The pre-repair file
    /// is backed up before this is returned, so no key list is ever the only
    /// record of what was there.
    case loadedRepaired(
        MonitorState,
        droppedSessionKeys: [String],
        sanitizedSessionKeys: [String],
        cappedSessionKeys: [String])
    case recoveredEmpty(PersistenceRecovery)
    case failed(PersistenceIssue)
}

public enum PersistenceError: Error, Equatable {
    case issue(PersistenceIssue)
    public init(_ issue: PersistenceIssue) { self = .issue(issue) }
}

public enum PersistenceHealth: Equatable, Sendable {
    case healthy(lastSuccessfulWrite: Date)
    case degraded(lastSuccessfulWrite: Date?, issue: PersistenceIssue)
    case unavailable(issue: PersistenceIssue)
}
