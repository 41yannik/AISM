import Foundation

/// Why a jump ended the way it did. Fixed identifiers, never free text, so the
/// log can be read by a tool and can never carry a window title or a path.
///
/// The four members after `raiseFailed` used to be indistinguishable: the panel
/// collapsed all of them into "Fenster reagiert nicht" and the underlying
/// `AXFailure.apiError(code)` was discarded, which made a real failure
/// impossible to diagnose after the fact.
public enum NavigationFailureClass: String, Codable, Equatable, Sendable, CaseIterable {
    case noFailure
    // Refusals: navigation never started.
    case ambiguous
    case unbound
    case staleBinding
    case notFresh
    case noResolution
    case accessibilityDenied
    /// WindowServer can enumerate foreign windows without this grant but may
    /// omit their titles, which removes the project discriminator.
    case screenRecordingDenied
    /// The Terminal automation grant is missing. A different problem than a
    /// missing Accessibility grant: the app still jumps, just not tab-precise.
    case automationDenied
    case adapterMissing
    case lookupTooSlow
    // Failures: navigation started and did not end verified.
    case appGone
    case raiseFailed
    case wrongAppInFront
    case wrongWindowInFront
    case verificationTimedOut
    /// Right app in front, but the host does not expose which window.
    case unverifiable
    case channelUnavailable

    public var isRefusal: Bool {
        switch self {
        case .noFailure, .appGone, .raiseFailed, .wrongAppInFront,
            .wrongWindowInFront, .verificationTimedOut, .unverifiable,
            .channelUnavailable:
            return false
        default:
            return true
        }
    }
}

public enum NavigationOutcomeKind: String, Codable, Equatable, Sendable {
    case verified
    case refused
    case failed
}

/// One jump attempt, content-free by construction. There is no field that can
/// hold a window title, a path, a session identifier or a provider name.
public struct NavigationOutcomeRecord: Codable, Equatable, Sendable {
    public var at: Date
    /// Stable host profile identifier (e.g. "apple-terminal"), not a bundle path.
    public var host: String
    /// Which navigation channel was attempted (e.g. "accessibility").
    public var channel: String
    public var outcome: NavigationOutcomeKind
    public var failureClass: NavigationFailureClass
    /// Raw AXError value when one was involved, so a systematic API failure
    /// stays diagnosable. 0 means "no AX error".
    public var apiErrorCode: Int32
    public var latencyMillis: Int
    public var attempts: Int
    /// Optional rollout diagnostics. They contain identifiers and timings only,
    /// never a path, title or session key, so old logs remain decodable.
    public var attemptID: UUID?
    public var commandStartMillis: Int?
    public var verificationMillis: Int?
    public var fallbackCount: Int?
    public var selectedRemedy: String?

    public init(
        at: Date,
        host: String,
        channel: String,
        outcome: NavigationOutcomeKind,
        failureClass: NavigationFailureClass = .noFailure,
        apiErrorCode: Int32 = 0,
        latencyMillis: Int = 0,
        attempts: Int = 1,
        attemptID: UUID? = nil,
        commandStartMillis: Int? = nil,
        verificationMillis: Int? = nil,
        fallbackCount: Int? = nil,
        selectedRemedy: String? = nil
    ) {
        self.at = at
        self.host = host
        self.channel = channel
        self.outcome = outcome
        self.failureClass = failureClass
        self.apiErrorCode = apiErrorCode
        self.latencyMillis = max(0, latencyMillis)
        self.attempts = max(0, attempts)
        self.attemptID = attemptID
        self.commandStartMillis = commandStartMillis.map { max(0, $0) }
        self.verificationMillis = verificationMillis.map { max(0, $0) }
        self.fallbackCount = fallbackCount.map { max(0, $0) }
        self.selectedRemedy = selectedRemedy
    }
}

/// Aggregate over the retained records, for the diagnostics view.
public struct NavigationOutcomeSummary: Equatable, Sendable {
    public var attempts: Int
    public var verified: Int
    public var refused: Int
    public var failed: Int
    public var byFailureClass: [NavigationFailureClass: Int]
    public var lastAttemptAt: Date?
    public var medianLatencyMillis: Int?

    public var verifiedShare: Double {
        attempts == 0 ? 0 : Double(verified) / Double(attempts)
    }

    public init(records: [NavigationOutcomeRecord]) {
        attempts = records.count
        verified = records.filter { $0.outcome == .verified }.count
        refused = records.filter { $0.outcome == .refused }.count
        failed = records.filter { $0.outcome == .failed }.count
        byFailureClass = records.reduce(into: [:]) { counts, record in
            guard record.failureClass != .noFailure else { return }
            counts[record.failureClass, default: 0] += 1
        }
        lastAttemptAt = records.map(\.at).max()
        let latencies = records.filter { $0.outcome != .refused }
            .map(\.latencyMillis).sorted()
        medianLatencyMillis = latencies.isEmpty ? nil : latencies[latencies.count / 2]
    }
}

/// Bounded, owner-only record of jump attempts. Same shape and the same file
/// permissions as `ShadowComparisonLog`; unlike that one it is also READ, by
/// diagnostics and by the navigation lab.
public struct NavigationOutcomeLog: Sendable {
    public static let maxRecords = 200
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func read() -> [NavigationOutcomeRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([NavigationOutcomeRecord].self, from: data)) ?? []
    }

    public func summary() -> NavigationOutcomeSummary {
        NavigationOutcomeSummary(records: read())
    }

    /// Every attempt is recorded, including refusals: a jump that never started
    /// is exactly the case a user complains about, so it must not be the case
    /// the log is silent about.
    @discardableResult
    public func append(_ record: NavigationOutcomeRecord) -> Bool {
        var records = read()
        records.append(record)
        records = Array(records.suffix(Self.maxRecords))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(records) else { return false }
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        guard (try? data.write(to: url, options: .atomic)) != nil else { return false }
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o600], ofItemAtPath: url.path)
        return true
    }
}
