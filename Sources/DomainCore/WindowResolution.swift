import Foundation

/// Opaque, process-local identity for one live AX window. Tokens are created
/// by AccessibilityKit and deliberately reveal neither a private CGWindowID
/// nor window content. They are never valid across app launches.
public struct WindowToken: RawRepresentable, Codable, Hashable, Sendable {
    public var rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

/// Volatile, normalized window identity. Deliberately NO raw window titles:
/// `workspaceToken` is derived from the workspace/cwd path, never from the
/// title; the title itself is discarded in WindowCandidateBuilder and never
/// reaches this type or gets persisted.
public struct WindowFingerprint: Codable, Equatable, Sendable {
    public var hostBundleID: String
    /// PID that owned the AX window when captured. WindowToken is valid only
    /// for this process, which also disambiguates multiple host instances.
    public var hostPID: Int32?
    public var windowToken: WindowToken
    /// Normalized repo-root/workspace token (hash), no cleartext path needed.
    public var workspaceToken: String?
    public var capturedAt: Date

    public init(
        hostBundleID: String, hostPID: Int32? = nil, windowToken: WindowToken,
        workspaceToken: String?, capturedAt: Date
    ) {
        self.hostBundleID = hostBundleID
        self.hostPID = hostPID
        self.windowToken = windowToken
        self.workspaceToken = workspaceToken
        self.capturedAt = capturedAt
    }

    private enum CodingKeys: String, CodingKey {
        case hostBundleID, hostPID, windowToken, windowNumber, workspaceToken, capturedAt
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        hostBundleID = try values.decode(String.self, forKey: .hostBundleID)
        hostPID = try values.decodeIfPresent(Int32.self, forKey: .hostPID)
        workspaceToken = try values.decodeIfPresent(String.self, forKey: .workspaceToken)
        capturedAt = try values.decode(Date.self, forKey: .capturedAt)
        if let token = try values.decodeIfPresent(WindowToken.self, forKey: .windowToken) {
            windowToken = token
        } else {
            // Compatibility with the unused Phase-C/D persisted contract.
            // A legacy token cannot resolve after restart and therefore can
            // only degrade safely; it never maps to a new live AX element.
            let legacyNumber = try values.decode(Int.self, forKey: .windowNumber)
            windowToken = WindowToken(rawValue: "legacy:\(legacyNumber)")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(hostBundleID, forKey: .hostBundleID)
        try values.encodeIfPresent(hostPID, forKey: .hostPID)
        try values.encode(windowToken, forKey: .windowToken)
        try values.encodeIfPresent(workspaceToken, forKey: .workspaceToken)
        try values.encode(capturedAt, forKey: .capturedAt)
    }
}

public enum MatchReason: String, Codable, Equatable, Sendable {
    case sessionIDMatch
    /// The host's own per-window identifier, recorded at hook time.
    case windowLocatorMatch
    case ttyMatch
    case processIdentityMatch
    case ancestorMatch
    case workspaceRootMatch
    case cwdWorktreeMatch
    case projectNameMatch
    case hostBundleIDMatch
    case freshFocus
}

public struct RankedCandidate: Codable, Equatable, Sendable {
    public var fingerprint: WindowFingerprint
    public var score: Int
    public var reasons: [MatchReason]

    public init(fingerprint: WindowFingerprint, score: Int, reasons: [MatchReason]) {
        self.fingerprint = fingerprint
        self.score = score
        self.reasons = reasons
    }
}

public enum AvailabilityReason: String, Codable, Equatable, Sendable {
    case axDenied
    case adapterMissing
    case timedOut
}

/// Contract for Phase D navigation: only `unique` and fresh may navigate.
public enum WindowResolution: Codable, Equatable, Sendable {
    case unbound
    case unique(candidate: WindowFingerprint, score: Int, reasons: [MatchReason])
    case ambiguous(candidates: [RankedCandidate])
    case unavailable(reason: AvailabilityReason)
    case stale(lastKnown: WindowFingerprint)
}
