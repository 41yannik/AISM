import Foundation

public enum AXTrustState: Equatable, Sendable {
    case unknown
    case denied
    case granted
}

/// Deterministic trust state machine (review 10.6): changes are detected
/// without an app restart. The low-frequency poll only runs while trust is
/// not granted; revocation surfaces through AX failures and the next update.
public struct AXOnboardingModel: Equatable {
    public private(set) var state: AXTrustState = .unknown

    public init() {}

    /// Feeds a fresh trust reading; returns true when the state changed
    /// (callers use that to refresh UI and start/stop resolution).
    public mutating func update(trusted: Bool) -> Bool {
        let next: AXTrustState = trusted ? .granted : .denied
        guard next != state else { return false }
        state = next
        return true
    }

    public var shouldPoll: Bool { state != .granted }
}
