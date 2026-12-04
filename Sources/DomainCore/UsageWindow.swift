import Foundation

/// A provider's subscription-window state exactly as the provider wrote it
/// down. Display-only: AISM never computes percentages or resets of its
/// own — what the provider did not state stays absent (the "never compute
/// reset times yourself" rule).
public struct UsageWindow: Equatable, Sendable {
    /// Percent of the window consumed, as reported (0...100).
    public var usedPercent: Double
    /// Window length in minutes as reported (e.g. 300 = 5 h, 10080 = 7 d).
    public var windowMinutes: Int
    /// When the window resets, as reported. nil when the provider omitted it.
    public var resetsAt: Date?

    /// Exact complement of the provider-reported consumption. This is a
    /// presentation transform, not an estimate: AISM never derives the
    /// provider's allowance from token counts.
    public var remainingPercent: Double { 100 - usedPercent }

    /// Fail-closed constructor: any value outside its sane range drops the
    /// whole window rather than displaying a figure nobody can trust.
    public init?(
        validatedPercent: Double,
        windowMinutes: Int,
        resetsAtEpochSeconds: Int? = nil
    ) {
        let reset = resetsAtEpochSeconds.flatMap { seconds in
            seconds > 0 ? Date(timeIntervalSince1970: TimeInterval(seconds)) : nil
        }
        self.init(
            validatedPercent: validatedPercent,
            windowMinutes: windowMinutes,
            resetsAt: reset)
    }

    /// Variant for providers that report an ISO-8601 reset timestamp rather
    /// than epoch seconds. The timestamp is still provider-owned; callers may
    /// parse it but must never manufacture one.
    public init?(
        validatedPercent: Double,
        windowMinutes: Int,
        resetsAt: Date?
    ) {
        guard validatedPercent.isFinite,
            validatedPercent >= 0, validatedPercent <= 100,
            windowMinutes > 0
        else { return nil }
        self.usedPercent = validatedPercent
        self.windowMinutes = windowMinutes
        self.resetsAt = resetsAt
    }
}
