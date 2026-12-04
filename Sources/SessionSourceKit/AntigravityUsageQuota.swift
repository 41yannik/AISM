import DomainCore
import Foundation

/// The current Antigravity windows, asked from Antigravity CLI itself with
/// `agy -p "/usage" --output-format json` (owner decision 2026-11-25, ADR-021
/// amendment). The CLI answers with its own credential; AISM reads no token
/// and opens no connection. The command runs no model turn (`num_turns` 0).
///
/// Signed out, the same command opens the browser and waits, so a caller asks
/// only after `agy models` confirmed the sign-in.
///
/// Only window lengths, shares and reset times survive the parser. Any doubt
/// fails closed.
public enum AntigravityUsageQuota {
    static let arguments = ["-p", "/usage", "--output-format", "json"]
    public static let defaultTimeout: TimeInterval = 10

    /// The probe's working directory below the provider home, so it never
    /// runs inside a project of the user.
    public static let probeDirectoryRelativePath = ".config/ai-session-monitor/antigravity-usage"

    public static func probeDirectory(home: URL) -> URL {
        home.appendingPathComponent(probeDirectoryRelativePath, isDirectory: true)
    }

    public static func read(
        executablePath: String,
        environment: [String: String],
        workingDirectory: URL,
        timeout: TimeInterval = AntigravityUsageQuota.defaultTimeout
    ) async -> [UsageWindow]? {
        guard
            let output = await QuotaChildProcess.runCollectingOutputAsync(
                executablePath: executablePath, arguments: arguments,
                environment: environment, workingDirectory: workingDirectory,
                timeout: timeout)
        else { return nil }
        return parse(output: output)
    }

    /// One window per length. The model groups have separate limits of the
    /// same length; the one with the least left is shown, as in the
    /// status-line snapshot. A bucket AISM cannot read makes the answer
    /// doubtful.
    public static func parse(output: Data) -> [UsageWindow]? {
        guard output.count <= QuotaChildProcess.maxOutputBytes,
            let object = try? JSONSerialization.jsonObject(with: output) as? [String: Any],
            object["status"] as? String == "SUCCESS",
            let command = object["command"] as? [String: Any],
            command["name"] as? String == "usage",
            let data = command["data"] as? [String: Any],
            let groups = data["groups"] as? [[String: Any]]
        else { return nil }
        var byMinutes: [Int: UsageWindow] = [:]
        for group in groups {
            guard let buckets = group["buckets"] as? [[String: Any]] else { return nil }
            for bucket in buckets {
                if boolean(bucket["disabled"]) == true { continue }
                guard let window = window(bucket) else { return nil }
                if let existing = byMinutes[window.windowMinutes],
                    existing.usedPercent >= window.usedPercent
                {
                    continue
                }
                byMinutes[window.windowMinutes] = window
            }
        }
        guard !byMinutes.isEmpty else { return nil }
        return Array(
            byMinutes.values.sorted { $0.windowMinutes < $1.windowMinutes }
                .prefix(UsageLedger.maxWindowsPerSession))
    }

    private static func window(_ bucket: [String: Any]) -> UsageWindow? {
        let minutes: Int
        switch bucket["window"] as? String {
        case "5h": minutes = 300
        case "weekly": minutes = 10_080
        default: return nil
        }
        guard let number = bucket["remaining_fraction"] as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID(),
            (0...1).contains(number.doubleValue)
        else { return nil }
        var reset: Date?
        if let raw = bucket["reset_time"], !(raw is NSNull) {
            guard let text = raw as? String, let date = ClaudeUsageQuota.parseDate(text),
                date.timeIntervalSince1970 > 0
            else { return nil }
            reset = date
        }
        return UsageWindow(
            validatedPercent: (1 - number.doubleValue) * 100, windowMinutes: minutes, resetsAt: reset)
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return nil }
        return number.boolValue
    }
}
