import Foundation
import DomainCore

/// System boundary for "does this exact process still exist?". PID alone is
/// insufficient (reuse); implementations must compare the start time too.
public protocol ProcessProbing: Sendable {
    func isAlive(_ identity: ProcessIdentity) -> Bool
}
