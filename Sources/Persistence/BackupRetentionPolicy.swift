import Foundation

/// Which state-file sidecars `FileStateStore` may prune, and which of them.
///
/// Every migration, repair and quarantine writes a full copy of the state file
/// next to it, and until now nothing ever removed one short of "delete session
/// data". Each copy is session metadata the user never asked to keep twice.
/// This bounds them: the newest `keepPerKind` of EACH kind survive, so a run of
/// repairs cannot push out the one legacy backup an older build would need.
///
/// Pure and deterministic. The file system walk, ownership and symlink checks
/// live in `FileStateStore`; this only decides, given names and dates.
public enum BackupRetentionPolicy {

    /// Newest copies kept per kind. Mirrors the hook-backup cap (five per
    /// target) so one number governs every backup AISM writes.
    public static let keepPerKind = 5

    public enum Kind: Equatable, CaseIterable, Sendable {
        /// `<stem>.v<N>-backup-<uuid>.json`: the pre-migration original. One
        /// kind for every N; a V1 and a V5 backup compete for the same slots.
        case legacy
        /// `<stem>.repaired-<uuid>.json`: the pre-repair original.
        case repaired
        /// `<stem>.corrupt-<uuid>.json`: an undecodable or unreadable file.
        case corrupt
        /// `<stem>.newer-schema-v<N>-<uuid>.json`: a file a newer AISM wrote,
        /// preserved byte for byte for that build to read again.
        case newerSchema
    }

    public struct Candidate: Equatable, Sendable {
        public var name: String
        public var modifiedAt: Date

        public init(name: String, modifiedAt: Date) {
            self.name = name
            self.modifiedAt = modifiedAt
        }
    }

    /// The sidecar kind a file name denotes for the state file `<stem>.json`,
    /// or nil for the live file and for anything this store does not own.
    /// Exact prefix and `.json` suffix; a name that merely contains "backup"
    /// is not ours.
    public static func kind(ofSidecar name: String, stem: String) -> Kind? {
        guard name.hasSuffix(".json") else { return nil }
        if name.hasPrefix("\(stem).v"), name.contains("-backup-") { return .legacy }
        if name.hasPrefix("\(stem).repaired-") { return .repaired }
        if name.hasPrefix("\(stem).corrupt-") { return .corrupt }
        if name.hasPrefix("\(stem).newer-schema-") { return .newerSchema }
        return nil
    }

    /// Names to remove so that at most `keep` of each kind remain. Newest by
    /// modification date survive; equal dates fall back to the name, later
    /// name kept, so the answer is the same on every run. Names in
    /// `protecting` are never returned (the backup this load just wrote, in
    /// case a clock skew dates it older than its siblings), and a name that is
    /// not a sidecar of `stem` is never returned either.
    public static func namesToPrune(
        _ candidates: [Candidate],
        stem: String,
        keep: Int = keepPerKind,
        protecting: Set<String> = []
    ) -> [String] {
        var byKind: [Kind: [Candidate]] = [:]
        for candidate in candidates {
            guard let kind = kind(ofSidecar: candidate.name, stem: stem) else { continue }
            byKind[kind, default: []].append(candidate)
        }
        var pruned: [String] = []
        for kind in Kind.allCases {
            guard let group = byKind[kind], group.count > keep else { continue }
            let newestFirst = group.sorted { lhs, rhs in
                if lhs.modifiedAt != rhs.modifiedAt { return lhs.modifiedAt > rhs.modifiedAt }
                return lhs.name > rhs.name
            }
            for candidate in newestFirst.dropFirst(max(0, keep))
            where !protecting.contains(candidate.name) {
                pruned.append(candidate.name)
            }
        }
        return pruned.sorted()
    }
}
