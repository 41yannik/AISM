import Darwin
import Foundation

/// One shared budget for a whole relay invocation. Reading stdin, sending to
/// the socket and spooling each used to carry an independent timeout, so the
/// worst case was their sum rather than the promised total.
///
/// CLOCK_MONOTONIC, so a clock adjustment during the call cannot extend or
/// collapse the budget.
public struct MonotonicDeadline: Sendable {
    private let absolute: TimeInterval

    public init(budget: TimeInterval, now: TimeInterval = MonotonicDeadline.monotonicNow()) {
        absolute = now + max(0, budget)
    }

    /// Seconds left, never negative.
    public var remaining: TimeInterval {
        max(0, absolute - Self.monotonicNow())
    }

    public var isExpired: Bool { remaining <= 0 }

    /// The smaller of the remaining budget and `limit`, for a sub-step that
    /// must not consume everything that is left.
    public func remaining(cappedTo limit: TimeInterval) -> TimeInterval {
        min(remaining, max(0, limit))
    }

    public static func monotonicNow() -> TimeInterval {
        var value = timespec()
        clock_gettime(CLOCK_MONOTONIC, &value)
        return TimeInterval(value.tv_sec) + TimeInterval(value.tv_nsec) / 1_000_000_000
    }
}
