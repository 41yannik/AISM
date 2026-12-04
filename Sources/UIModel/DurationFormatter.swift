import Foundation

/// Formats how long a session has held its current activity, e.g. "5s",
/// "3m", "1h 4m". Pure and clock-injected (now passed in) for testability.
public enum DurationFormatter {
    public static func string(since start: Date, now: Date) -> String {
        let seconds = Int(max(0, now.timeIntervalSince(start)))
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        let remMinutes = minutes % 60
        return "\(hours)h \(remMinutes)m"
    }
}
