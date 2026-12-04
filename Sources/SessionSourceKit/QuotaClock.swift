import Foundation

/// Shared time bounds for provider-written quota readings.
public enum QuotaClock {
    /// How far past "now" a provider-written quota timestamp may lie and
    /// still count. Allows for small clock differences; anything later is
    /// refused rather than shown as the newest value.
    public static let futureTolerance: TimeInterval = 5 * 60
}
