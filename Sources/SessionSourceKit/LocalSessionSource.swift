import Foundation
import DomainCore

/// How far a source has actually been proven, so the product can say so
/// instead of implying uniform coverage.
public enum SourceVerification: String, Equatable, Sendable {
    /// Layout and turn semantics measured against a running client.
    case verifiedOnReferenceMachine
    /// File layout measured, turn semantics not yet observed live.
    case pathsVerifiedOnly
    /// Declared for completeness. Reads nothing and assumes no paths.
    case declaredUnverified
    /// No local session files are claimed or read. Lifecycle evidence arrives
    /// exclusively through the relay/emit boundary from a managed producer.
    case clientEventsOnly
}

public struct ScanResult: Equatable, Sendable {
    public var sessions: [ObservedSession]
    /// Provider records that were read successfully but are structurally known
    /// not to be user-visible top-level sessions. The differ uses these exact
    /// keys to retire an older persisted row without a roster-missing grace.
    public var excludedSessions: Set<SessionKey>
    /// Listed but not inspected this poll. Presence alone never refreshes status.
    public var deferredSessions: Set<SessionKey>
    /// False when the roster itself could not be read. The differ must not
    /// read that as "every session ended": an unreadable directory is not
    /// evidence of absence.
    public var rosterReadable: Bool
    /// True when the roster could not be read only because it exceeds the
    /// adapter's size cap. Still "unreadable" for absence purposes, but it is
    /// not a loss of the observation channel: the sessions are presumably
    /// still listed, the file is just too big to parse safely.
    public var rosterOversized: Bool
    /// Keys the provider's own readable roster still lists whose recorded PID
    /// the kernel reports as not running. Kernel evidence about a listed entry,
    /// never a statement about an entry the roster removed, and never an entry
    /// the adapter dropped because of its own session cap.
    public var processGoneSessions: Set<SessionKey>
    /// Keys the provider's readable roster no longer lists although it did
    /// earlier in this process lifetime, whose last-listed PID generation the
    /// kernel no longer runs (PID absent, or reused with another start time).
    /// Removal alone is not reported here: a removal while the recorded
    /// generation still runs carries no kernel evidence.
    public var removedProcessGoneSessions: Set<SessionKey>
    public var diagnostics: SourceDiagnostics

    public init(
        sessions: [ObservedSession] = [],
        excludedSessions: Set<SessionKey> = [], deferredSessions: Set<SessionKey> = [],
        rosterReadable: Bool = false,
        rosterOversized: Bool = false,
        processGoneSessions: Set<SessionKey> = [],
        removedProcessGoneSessions: Set<SessionKey> = [],
        diagnostics: SourceDiagnostics = SourceDiagnostics()
    ) {
        self.sessions = sessions
        self.excludedSessions = excludedSessions
        self.deferredSessions = deferredSessions
        self.rosterReadable = rosterReadable
        self.rosterOversized = rosterOversized
        self.processGoneSessions = processGoneSessions
        self.removedProcessGoneSessions = removedProcessGoneSessions
        self.diagnostics = diagnostics
    }
}

/// What the previous scan saw about a file, so an unchanged file can be
/// skipped. Keyed by `SessionKey.storageKey`.
public typealias KnownFileFacts = [String: FileFacts]

/// A provider's own on-disk session state, read structurally.
public protocol LocalSessionSource: Sendable {
    /// Canonical `AIProviderCatalog` id.
    var providerID: String { get }
    var verification: SourceVerification { get }
    /// - Parameter previous: last known size and mtime per session. A file that
    ///   has not changed cannot have a new last line, so the adapter may skip
    ///   reading its tail and report the carried-over phase instead. This turns
    ///   the common case into a single `stat`.
    func scan(now: Date, previous: KnownFileFacts) -> ScanResult
}

public extension LocalSessionSource {
    func scan(now: Date) -> ScanResult { scan(now: now, previous: [:]) }
}

/// Registered for providers whose local layout has not been verified on a real
/// installation. It reads nothing and, deliberately, contains no paths: an
/// invented path is worse than an honest gap, because a wrong guess would
/// produce confident nonsense.
public struct DeclaredUnverifiedSource: LocalSessionSource {
    public let providerID: String
    public var verification: SourceVerification { .declaredUnverified }

    public init(providerID: String) {
        self.providerID = providerID
    }

    public func scan(now: Date, previous: KnownFileFacts) -> ScanResult {
        ScanResult(sessions: [], rosterReadable: false)
    }
}

/// Registered for clients whose lifecycle evidence is delivered exclusively
/// through the relay/emit boundary. Like `DeclaredUnverifiedSource` it reads
/// nothing and contains no paths, but it states a different fact: there is no
/// local layout to verify, so "declared but unverified" would be the wrong
/// honest label.
public struct ClientEventsOnlySource: LocalSessionSource {
    public let providerID: String
    public var verification: SourceVerification { .clientEventsOnly }

    public init(providerID: String) {
        self.providerID = providerID
    }

    public func scan(now: Date, previous: KnownFileFacts) -> ScanResult {
        ScanResult(sessions: [], rosterReadable: false)
    }
}

public enum LocalSourceRegistry {
    /// Providers with a verified or path-verified local layout.
    public static let readingProviderIDs = [
        "claude-code", "codex", "kimi-code", "qwen-code", "grok",
        "opencode", "mimo-code", "muse-code", "antigravity",
    ]
    /// Providers that are declared but read nothing.
    public static let declaredProviderIDs = [
        "gemini-cli", "llama", "mistral-vibe", "deepseek", "glm",
        "cline", "kilo-code", "droid",
    ]
    /// Clients that deliver lifecycle events only and claim no local files.
    public static let clientOnlyProviderIDs = [
        "cursor"
    ]

    public static func `default`(
        fileSystem: LocalFileSystem = .live,
        processStartTime: any ProcessStartTimeProviding = SysctlProcessStartTime(),
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [any LocalSessionSource] {
        var sources: [any LocalSessionSource] = [
            ClaudeCodeLocalSource(
                home: home, fileSystem: fileSystem,
                processStartTime: processStartTime),
            CodexLocalSource(home: home, fileSystem: fileSystem),
            KimiCodeLocalSource(home: home, fileSystem: fileSystem),
            QwenCodeLocalSource(
                home: home, fileSystem: fileSystem,
                processStartTime: processStartTime),
            GrokLocalSource(
                home: home, fileSystem: fileSystem,
                processStartTime: processStartTime),
            MuseLocalSource(home: home),
            AntigravityLocalSource(home: home, fileSystem: fileSystem),
        ]
        for member in AIProviderCatalog.openCodeFamily {
            sources.append(OpenCodeLocalSource(member: member, home: home))
        }
        sources.append(contentsOf: declaredProviderIDs.map(DeclaredUnverifiedSource.init))
        sources.append(contentsOf: clientOnlyProviderIDs.map(ClientEventsOnlySource.init))
        return sources
    }
}
