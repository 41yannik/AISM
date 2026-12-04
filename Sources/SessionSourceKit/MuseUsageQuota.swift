import DomainCore
import Foundation

/// Reads Muse Code's subscription allowance via `muse usage --json` through
/// `QuotaChildProcess` (own process group, bounded timeout, `MUSE_NO_AUTO_UPDATE=1`,
/// `HOME` pinned to the configured provider home).
///
/// Extracts only numbers-only subscription windows or an explicit
/// `.notLoggedIn` state. Any unrecognized or malformed JSON fails closed (`nil`).
public enum MuseUsageQuota {
    public struct Reading: Equatable, Sendable {
        public var windows: [UsageWindow]
        public var limitsProvided: Bool

        public init(windows: [UsageWindow], limitsProvided: Bool = true) {
            self.windows = windows
            self.limitsProvided = limitsProvided
        }
    }

    public enum Result: Equatable, Sendable {
        case reading(Reading)
        case notLoggedIn
    }

    public static let defaultTimeout: TimeInterval = 5

    public static func read(
        executablePath: String,
        home: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        timeout: TimeInterval = MuseUsageQuota.defaultTimeout
    ) async -> Result? {
        let childEnv = MuseLocalSource.childEnvironment(home: home, base: environment)
        guard
            let output = await QuotaChildProcess.runCollectingOutputAsync(
                executablePath: executablePath,
                arguments: ["usage", "--json"],
                environment: childEnv,
                workingDirectory: nil,
                timeout: timeout)
        else { return nil }
        return parse(output: output)
    }

    /// Parses `muse usage --json` strictly. Fails closed (`nil`) on unknown
    /// shape, malformed numbers, or unparseable reset timestamps.
    public static func parse(output: Data) -> Result? {
        guard output.count <= QuotaChildProcess.maxOutputBytes,
            let object = try? JSONSerialization.jsonObject(with: output) as? [String: Any]
        else { return nil }

        if let rawVersion = object["schemaVersion"], exactInteger(rawVersion) != 1 {
            return nil
        }

        // Real `muse usage --json` (schemaVersion 1) reports an account without
        // a subscription plan as `allowance: null` + `reason: "no_allowance"`.
        // Any other `allowance: null` payload (unknown reason, missing version,
        // conflicting `authenticated`, `limitsProvided`, or `windows`) fails
        // closed immediately.
        if object["allowance"] is NSNull {
            guard exactInteger(object["schemaVersion"]) == 1,
                object["reason"] as? String == "no_allowance"
            else { return nil }
            return .reading(Reading(windows: [], limitsProvided: false))
        }

        if isNotLoggedIn(object) {
            return .notLoggedIn
        }

        if jsonBoolean(object["limitsProvided"]) == false
            || jsonBoolean(object["limits_provided"]) == false
            || jsonBoolean(object["rate_limits_available"]) == false
        {
            return .reading(Reading(windows: [], limitsProvided: false))
        }

        var windows: [UsageWindow] = []
        if let array = object["windows"] as? [[String: Any]] {
            for item in array {
                guard let parsed = parseWindowObject(item, fallbackKey: nil) else { return nil }
                windows.append(parsed)
            }
        } else if let map =
            (object["limits"] as? [String: Any])
            ?? (object["rateLimits"] as? [String: Any])
            ?? (object["rate_limits"] as? [String: Any])
            ?? (object["allowance"] as? [String: Any])
            ?? (object["quota"] as? [String: Any])
        {
            if let direct = parseWindowObject(map, fallbackKey: nil) {
                windows.append(direct)
            } else {
                for key in map.keys.sorted() {
                    guard let raw = map[key], !(raw is NSNull) else { continue }
                    guard let entry = raw as? [String: Any],
                        let parsed = parseWindowObject(entry, fallbackKey: key)
                    else { return nil }
                    windows.append(parsed)
                }
            }
        } else if let direct = parseWindowObject(object, fallbackKey: nil) {
            windows.append(direct)
        } else {
            return nil
        }

        var seen = Set<Int>()
        var unique: [UsageWindow] = []
        for window in windows {
            guard seen.insert(window.windowMinutes).inserted else { return nil }
            unique.append(window)
        }
        guard !unique.isEmpty else { return nil }
        unique.sort { $0.windowMinutes < $1.windowMinutes }
        return .reading(
            Reading(windows: Array(unique.prefix(UsageLedger.maxWindowsPerSession))))
    }

    // MARK: Helpers

    private static func isNotLoggedIn(_ object: [String: Any]) -> Bool {
        for key in ["loggedIn", "logged_in", "authenticated"] {
            if jsonBoolean(object[key]) == false { return true }
        }
        for key in ["status", "state", "error", "code"] {
            if let raw = object[key] as? String {
                switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "not_logged_in", "notloggedin", "unauthenticated", "signed_out", "logged_out":
                    return true
                default:
                    continue
                }
            }
        }
        return false
    }

    private static func parseWindowObject(
        _ info: [String: Any], fallbackKey: String?
    ) -> UsageWindow? {
        guard let usedPercent = extractUsedPercent(from: info) else { return nil }
        guard let minutes = extractMinutes(from: info, fallbackKey: fallbackKey), minutes > 0
        else { return nil }
        var resetsAt: Date?
        for key in ["resetsAt", "resets_at", "resetTime", "reset_time"] {
            if let raw = info[key], !(raw is NSNull) {
                guard let parsed = parseReset(raw) else { return nil }
                resetsAt = parsed
                break
            }
        }
        return UsageWindow(
            validatedPercent: usedPercent, windowMinutes: minutes, resetsAt: resetsAt)
    }

    private static func extractUsedPercent(from info: [String: Any]) -> Double? {
        for key in ["usedPercent", "used_percent", "utilization", "used_percentage"] {
            if let value = finiteNumber(info[key]) {
                return value
            }
        }
        for key in ["remainingPercent", "remaining_percent", "remaining_percentage"] {
            if let remaining = finiteNumber(info[key]), remaining >= 0, remaining <= 100 {
                return 100 - remaining
            }
        }
        for key in ["remainingFraction", "remaining_fraction"] {
            if let fraction = finiteNumber(info[key]), fraction >= 0, fraction <= 1 {
                return (1 - fraction) * 100
            }
        }
        if let used = finiteNumber(info["used"]),
            let limit = finiteNumber(info["limit"]),
            used >= 0, limit > 0, used <= limit
        {
            return (used / limit) * 100
        }
        return nil
    }

    private static func extractMinutes(from info: [String: Any], fallbackKey: String?) -> Int? {
        for key in ["windowMinutes", "window_minutes", "durationMinutes", "duration_minutes"] {
            if let minutes = exactInteger(info[key]), minutes > 0 {
                return minutes
            }
        }
        let label = (info["window"] as? String) ?? (info["period"] as? String) ?? fallbackKey
        guard let label else { return nil }
        switch label.lowercased() {
        case "hourly", "1h", "hour": return 60
        case "five_hour", "5h", "5_hour", "short", "session": return 300
        case "daily", "1d", "24h", "day": return 1_440
        case "seven_day", "7d", "7_day", "weekly", "week": return 10_080
        case "monthly", "30d", "month": return 43_200
        default: return nil
        }
    }

    private static func parseReset(_ raw: Any) -> Date? {
        if let text = raw as? String {
            guard let date = ClaudeUsageQuota.parseDate(text), date.timeIntervalSince1970 > 0
            else { return nil }
            return date
        }
        if let seconds = exactInteger(raw), seconds > 0 {
            return Date(timeIntervalSince1970: TimeInterval(seconds))
        }
        return nil
    }

    private static func jsonBoolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber,
            CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return nil }
        return number.boolValue
    }

    private static func finiteNumber(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    private static func exactInteger(_ value: Any?) -> Int? {
        guard let double = finiteNumber(value),
            double.rounded() == double,
            abs(double) < 1e15
        else { return nil }
        return Int(double)
    }
}
