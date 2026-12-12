import Foundation
import DomainCore
import HookContract
import RelayKit

/// Replays deferred hook events, including overflow recovered after a crash.
///
/// Ordering is safe by construction: `observedAt` travels on the wire, so the
/// reducer's late guards apply exactly as they would have live. A drained
/// `Stop` older than the current evidence is correctly ignored rather than
/// resurrecting a finished turn.
///
/// Idempotency is free: relay event ids are UUIDs and `MonitorState`
/// deduplicates the last 512 of them, so a crash between draining and applying
/// costs at most a repeated no-op.
public enum SpoolDrainer {

    public struct Result: Equatable, Sendable {
        public var applied: Int
        public var skippedInvalid: Int
        public var truncated: Bool

        public init(applied: Int = 0, skippedInvalid: Int = 0, truncated: Bool = false) {
            self.applied = applied
            self.skippedInvalid = skippedInvalid
            self.truncated = truncated
        }
    }

    @discardableResult
    public static func drain(
        config: EventSpool.Config,
        apply: (SessionEvent) async -> Void,
        now: @Sendable () -> Date = { Date() }
    ) async -> Result {
        guard var data = EventSpool.claimForDraining(config) else { return Result() }

        var result = Result()
        if data.count > config.maxBytes {
            // Keep the NEWEST bytes: the most recent events describe the state
            // the user is looking at now. The first (partial) line is dropped
            // below because it fails to decode.
            data = data.suffix(config.maxBytes)
            result.truncated = true
        }

        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard let wire = try? JSONDecoder().decode(WireEvent.self, from: Data(line)),
                let event = try? HookEventMapper.sessionEvent(from: wire, receivedAt: now())
            else {
                result.skippedInvalid += 1
                continue
            }
            await apply(event)
            result.applied += 1
        }

        EventSpool.finishDraining(config)
        return result
    }
}
