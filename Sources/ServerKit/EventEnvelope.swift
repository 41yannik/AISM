import Foundation
import DomainCore

/// A decoded, validated event plus host ingestion metadata. `ingestSequence`
/// is a monotonic host counter; the single queue consumer applies envelopes in
/// this order, so out-of-order socket delivery cannot reorder application.
public struct EventEnvelope: Sendable {
    public let event: SessionEvent
    public let ingestSequence: UInt64
    public let receivedAt: Date
    public init(event: SessionEvent, ingestSequence: UInt64, receivedAt: Date) {
        self.event = event
        self.ingestSequence = ingestSequence
        self.receivedAt = receivedAt
    }
}
