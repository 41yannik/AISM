import Foundation
import DomainCore

/// Structurally content-free observation vocabulary.
///
/// INVARIANT, mechanically enforced by `SchemaShapeTests`: no type in this file
/// has a stored `String` property except filesystem paths and `SessionKey`,
/// both of which the domain already carries. Prompt text, tool arguments, file
/// names, conversation titles and auth tokens cannot be represented by these
/// types at all, so no parser mistake can leak them.

/// Where a session stands inside its turn, derived from the newest
/// classifiable line of the provider's own transcript.
public enum TurnPhase: String, Equatable, Sendable, CaseIterable {
    /// Assistant message whose stop reason is a tool call: the tool is running.
    case toolRunning
    /// A tool result was written back, so the model call is in flight.
    case modelCallInFlight
    /// A user turn started but no assistant line followed yet.
    case userTurnStarted
    /// Assistant message that ended the turn.
    case turnFinished
    /// The provider stopped because it reached its available turn/session
    /// budget. This is deliberately distinct from `turnFinished`: work did
    /// not complete and the user needs to decide what happens next.
    case sessionLimitReached
    /// The user stopped the turn (ESC). Not a finished task: the session
    /// waits for the next instruction.
    case interrupted
    /// The provider asked for a permission and nothing has answered it yet.
    /// Deliberately distinct from `toolRunning`: the tool is not running, the
    /// session is blocked on a person. Whether this is worth showing is a
    /// question of dwell time, not of the phase, so the decision lives in
    /// `LocalSourceScanner`, not here.
    case awaitingUserPermission
    /// A known line with no phase meaning, or nothing classifiable at all.
    case indeterminate

    /// Only these two mean "the agent is doing something right now". A session
    /// waiting for a permission is explicitly not among them.
    public var isActive: Bool {
        self == .toolRunning || self == .modelCallInFlight
    }
}

/// The TYPES of the content blocks on a line, never their content.
public struct BlockShape: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let text = BlockShape(rawValue: 1 << 0)
    public static let toolUse = BlockShape(rawValue: 1 << 1)
    public static let toolResult = BlockShape(rawValue: 1 << 2)
    public static let image = BlockShape(rawValue: 1 << 3)
    public static let thinking = BlockShape(rawValue: 1 << 4)
    public static let other = BlockShape(rawValue: 1 << 5)
}

public struct TranscriptSignal: Equatable, Sendable {
    public let phase: TurnPhase
    /// The LINE's own timestamp, never `now()`. This is what makes a stale
    /// observation lose against a newer hook event instead of overriding it.
    public let at: Date
    public let isSidechain: Bool
    public let shape: BlockShape

    public init(phase: TurnPhase, at: Date, isSidechain: Bool, shape: BlockShape) {
        self.phase = phase
        self.at = at
        self.isSidechain = isSidechain
        self.shape = shape
    }
}

/// How much a single observation actually knows.
public enum ObservationBasis: String, Equatable, Sendable {
    /// A classifiable transcript line was read.
    case structural
    /// The transcript advanced but nothing could be classified.
    case growthOnly
    /// The session is registered but has no transcript evidence.
    case rosterOnly
    /// The transcript is byte-identical to the previous scan, so its phase was
    /// carried forward instead of re-read. Cheap and exact: a file that did not
    /// change cannot have a new last line.
    case unchanged
}

/// One session as the provider's own on-disk state describes it.
public struct ObservedSession: Equatable, Sendable {
    public let key: SessionKey
    public let pid: Int32?
    /// Microsecond-exact process start time from kernel metadata, never parsed from a
    /// second-resolution string: `LibprocProcessProbe` compares for exact
    /// equality, so an approximate value would declare the session dead on the
    /// very first reconciliation tick.
    public let processStartTimeMicros: Int64?
    /// Live ancestry captured by the local adapter. Empty means the source
    /// knows only the process itself.
    public let processTree: [Int32]
    public let cwd: String?
    /// The launch directory, frozen at first sight. `cwd` follows the agent
    /// into subdirectories; this does not (FUNC-001).
    public let workspaceRoot: String?
    public let startedAt: Date?
    public let phase: TurnPhase
    public let phaseAt: Date
    public let transcriptAdvancedAt: Date?
    public let transcriptSize: Int64?
    public let basis: ObservationBasis
    /// Newest modification instant across this session's sub-agent
    /// transcripts, from file attributes only — their content is never read.
    /// Nil when the provider has no sub-agent layout or nothing was found.
    public let backgroundActivityAt: Date?
    /// Scan time at which at least one background shell owned by this session
    /// (ADR-022) still held its `tasks/*.output` file open for writing. Never
    /// gated by phase here: whether it matters because the turn finished is a
    /// `LocalSourceScanner` decision, not an adapter one.
    public let backgroundShellObservedAt: Date?
    /// Normalized model identity from a structured provider field read in
    /// this scan (Qwen: the newest assistant record's `model`). Nil when the
    /// transcript was not re-read, the field was absent or the normalizer
    /// rejected it. Never a remembered or guessed value.
    public let modelIdentity: ModelIdentity?
    /// Timestamp of the assistant record `modelIdentity` came from. The model
    /// is evidence as of that record, not as of the scan or the newest line.
    public let modelObservedAt: Date?

    public init(
        key: SessionKey, pid: Int32?, processStartTimeMicros: Int64?,
        cwd: String?, workspaceRoot: String?, startedAt: Date?,
        phase: TurnPhase, phaseAt: Date,
        transcriptAdvancedAt: Date?, transcriptSize: Int64?,
        basis: ObservationBasis,
        processTree: [Int32] = [],
        backgroundActivityAt: Date? = nil,
        backgroundShellObservedAt: Date? = nil,
        modelIdentity: ModelIdentity? = nil,
        modelObservedAt: Date? = nil
    ) {
        self.key = key
        self.pid = pid
        self.processStartTimeMicros = processStartTimeMicros
        self.processTree = processTree
        self.cwd = cwd
        self.workspaceRoot = workspaceRoot
        self.startedAt = startedAt
        self.phase = phase
        self.phaseAt = phaseAt
        self.transcriptAdvancedAt = transcriptAdvancedAt
        self.transcriptSize = transcriptSize
        self.basis = basis
        self.backgroundActivityAt = backgroundActivityAt
        self.backgroundShellObservedAt = backgroundShellObservedAt
        self.modelIdentity = modelIdentity
        self.modelObservedAt = modelObservedAt
    }
}

/// Counters only. Never a path, never a session id.
public struct SourceDiagnostics: Equatable, Sendable {
    public var rosterEntries: Int
    public var skippedNotRunning: Int
    public var skippedPidReuse: Int
    public var transcriptsRead: Int
    public var linesUnparsable: Int
    public var linesTooLarge: Int
    /// Exact provider-declared child sessions intentionally left out of the
    /// top-level roster. Counter only; no identity or path leaves the source.
    public var subagentsExcluded: Int
    /// Rollouts whose bounded metadata header could not prove either a root or
    /// a child. They are omitted instead of guessed into an exact live row.
    public var headersUnclassified: Int
    /// Owned held `tasks/*.output` files across sessions in this scan
    /// (ADR-022). Counter only; no path or session id leaves the source.
    public var backgroundShellHolders: Int
    /// Roster entries of AISM's own Claude usage probe, which is a Claude
    /// Code process but no session.
    public var skippedUsageProbe: Int

    public init(
        rosterEntries: Int = 0, skippedNotRunning: Int = 0, skippedPidReuse: Int = 0,
        transcriptsRead: Int = 0, linesUnparsable: Int = 0, linesTooLarge: Int = 0,
        subagentsExcluded: Int = 0, headersUnclassified: Int = 0,
        backgroundShellHolders: Int = 0, skippedUsageProbe: Int = 0
    ) {
        self.rosterEntries = rosterEntries
        self.skippedNotRunning = skippedNotRunning
        self.skippedPidReuse = skippedPidReuse
        self.transcriptsRead = transcriptsRead
        self.linesUnparsable = linesUnparsable
        self.linesTooLarge = linesTooLarge
        self.subagentsExcluded = subagentsExcluded
        self.headersUnclassified = headersUnclassified
        self.backgroundShellHolders = backgroundShellHolders
        self.skippedUsageProbe = skippedUsageProbe
    }
}
