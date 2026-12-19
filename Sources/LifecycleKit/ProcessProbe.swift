import Foundation
import DomainCore

/// System boundary for "does this exact process still exist?". PID alone is
/// insufficient (reuse); implementations must compare the start time too.
public enum ProcessProbeResult: Equatable, Sendable {
    case alive
    case gone
    case unconfirmed
}

public protocol ProcessProbing: Sendable {
    func isAlive(_ identity: ProcessIdentity) -> Bool
    func result(for identity: ProcessIdentity) -> ProcessProbeResult
}

public extension ProcessProbing {
    func result(for identity: ProcessIdentity) -> ProcessProbeResult {
        isAlive(identity) ? .alive : .unconfirmed
    }
}
