import Foundation
import DomainCore

/// A bounded, ordered ingestion channel. Exactly one consumer drains it and
/// applies events in enqueue order. Overflow is reported, never silent.
public actor IngestionQueue {
    private let stream: AsyncStream<EventEnvelope>
    private let continuation: AsyncStream<EventEnvelope>.Continuation

    public init(capacity: Int = 4_096) {
        (stream, continuation) = AsyncStream.makeStream(
            of: EventEnvelope.self, bufferingPolicy: .bufferingOldest(capacity))
    }

    /// Returns false if the bounded buffer rejected the element (backpressure).
    public nonisolated func enqueue(_ envelope: EventEnvelope) -> Bool {
        switch continuation.yield(envelope) {
        case .enqueued: return true
        case .dropped, .terminated: return false
        @unknown default: return false
        }
    }

    public nonisolated func finish() { continuation.finish() }

    /// Drains the queue in order, applying each event via `apply`. Returns when
    /// the queue is finished and fully drained (the shutdown barrier).
    public func run(apply: @Sendable (SessionEvent) async -> Void) async {
        for await envelope in stream {
            await apply(envelope.event)
        }
    }
}
