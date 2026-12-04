import Foundation

/// Decides in which order the channels are tried for one target.
///
/// Pure and total: same target plus same channel set always yields the same
/// order, so a failed jump can be reproduced from the outcome log alone.
public enum NavigationChannelPlanner {

    /// Ordering, in this order:
    ///  1. precision descending, because a tab beats a window beats an app;
    ///  2. permission cost ascending, because a free path must never be
    ///     skipped in favour of one that makes the user grant something;
    ///  3. channel id, purely so the result is stable.
    ///
    /// Note what this does NOT do: it never drops a channel for being
    /// imprecise. The AX channel stays in the plan as a fallback even when a
    /// tab-precise channel is available, because the precise one may fail.
    public static func plan(
        for target: NavigationTarget,
        channels: [any NavigationChannel]
    ) -> [any NavigationChannel] {
        channels
            .filter { $0.canHandle(target) }
            .sorted { lhs, rhs in
                if lhs.precision != rhs.precision { return lhs.precision > rhs.precision }
                if lhs.permission.cost != rhs.permission.cost {
                    return lhs.permission.cost < rhs.permission.cost
                }
                return lhs.id.rawValue < rhs.id.rawValue
            }
    }
}
