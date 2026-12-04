import Foundation
import DomainCore

/// The current Claude 5-hour and weekly windows, asked from Claude Code
/// itself through its stream-json control request `get_usage`, the request
/// Claude Code's own IDE extension uses (owner decision 2026-10-08, ADR-021
/// amendment). Claude Code answers with its own credential; AISM reads no
/// token and makes no network call itself. The request starts no model turn:
/// the probe costs no usage and writes no transcript.
///
/// Without it the only source was the status line, which the VS Code
/// extension never runs, so the limits froze once the last terminal session
/// ended (2026-10-07: the snapshot stopped at 13:28, the minute the last
/// terminal session ended).
///
/// Only the two window numbers survive the parser. `JSONSerialization`
/// parses the whole answer line transiently; everything else in it (cost,
/// extra-usage and spend fields, model-scoped limits) is never kept, stored,
/// logged or shown. Any doubt fails closed: the caller then falls back to the
/// status-line snapshot.
public enum ClaudeUsageQuota {
    public struct Reading: Equatable, Sendable {
        /// Valid windows only, sorted by length. Never empty when
        /// `limitsProvided`.
        public var windows: [UsageWindow]
        /// False only when Claude Code said explicitly, with the JSON
        /// boolean `false`, that this sign-in has no subscription limit
        /// (for example an API-key login). Then `windows` is empty.
        public var limitsProvided: Bool

        public init(windows: [UsageWindow], limitsProvided: Bool = true) {
            self.windows = windows
            self.limitsProvided = limitsProvided
        }
    }

    typealias LineOutcome = QuotaChildProcess.LineOutcome<Reading>

    /// The control request id of the usage request.
    static let usageRequestID = "aism-usage"
    /// How long Claude Code gets to answer (it took 3.3 s when probed cold).
    public static let defaultTimeout: TimeInterval = 10

    /// The probe's working directory below the provider home. Claude Code
    /// lists every running process, the probe included, in its live roster
    /// `~/.claude/sessions/<pid>.json`; `ClaudeCodeLocalSource` skips roster
    /// entries in this directory so the probe never shows as a session.
    public static let probeDirectoryRelativePath = ".config/ai-session-monitor/claude-usage"

    public static func probeDirectory(home: URL) -> URL {
        home.appendingPathComponent(probeDirectoryRelativePath, isDirectory: true)
    }

    /// Stream-json in both directions, no hooks (the user's SessionStart
    /// hooks, AISM's relay among them, must not see a session that is none)
    /// and no MCP servers.
    static let arguments = [
        "--input-format", "stream-json",
        "--output-format", "stream-json",
        "--verbose",
        "--settings", #"{"disableAllHooks":true}"#,
        "--strict-mcp-config",
    ]

    /// The two control requests written to Claude Code's stdin.
    static func requestLines() -> Data {
        let lines = [
            #"{"type":"control_request","request_id":"aism-init","request":{"subtype":"initialize"}}"#,
            #"{"type":"control_request","request_id":"\#(usageRequestID)","request":{"subtype":"get_usage"}}"#,
        ]
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    /// Claude Code's window keys and their lengths, as the status line
    /// documents them (`ClaudeQuotaFile.documentedWindows`).
    static let windowKeys: [(key: String, minutes: Int)] = ClaudeQuotaFile.documentedWindows

    /// The windows of a `get_usage` answer, an empty reading with
    /// `limitsProvided == false` for an explicit "no subscription limit", or
    /// nil for any other line, an error answer or an answer without a valid
    /// window.
    public static func parse(responseLine: String) -> Reading? {
        if case .answer(let reading) = classify(Data(responseLine.utf8)) { return reading }
        return nil
    }

    static func classify(_ line: Data) -> LineOutcome {
        guard let object = try? JSONSerialization.jsonObject(with: line),
            let envelope = object as? [String: Any],
            envelope["type"] as? String == "control_response",
            let response = envelope["response"] as? [String: Any],
            response["request_id"] as? String == usageRequestID
        else { return .unrelated }
        guard response["subtype"] as? String == "success",
            let usage = response["response"] as? [String: Any]
        else { return .answer(nil) }
        // An API-key account has no subscription windows, and Claude Code
        // says so with the JSON boolean `false`: a statement, not a doubt
        // (plan F4). The JSON boolean only: the integer 1 or 0 is a mistyped
        // value, and a missing or null flag stays a doubt.
        let available = boolean(usage["rate_limits_available"])
        if available == false { return .answer(Reading(windows: [], limitsProvided: false)) }
        guard available == true, let limits = usage["rate_limits"] as? [String: Any]
        else { return .answer(nil) }
        var windows: [UsageWindow] = []
        for (key, minutes) in windowKeys {
            // An absent or null window is allowed; one that is present but
            // unreadable makes the whole answer doubtful.
            guard let raw = limits[key], !(raw is NSNull) else { continue }
            guard let window = window(raw, minutes: minutes) else { return .answer(nil) }
            windows.append(window)
        }
        guard !windows.isEmpty else { return .answer(nil) }
        return .answer(Reading(windows: windows.sorted { $0.windowMinutes < $1.windowMinutes }))
    }

    /// A JSON boolean only. The integer 1 is not `true`; reading it as a
    /// flag would turn a mistyped answer into a live one (core rule 1).
    private static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber,
            CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return nil }
        return number.boolValue
    }

    /// One present window, or nil when its share is missing, mistyped or out
    /// of range. A reset Claude Code sent but AISM cannot read is not "no
    /// reset": it invalidates the window, so the expired-window guard is
    /// never bypassed.
    private static func window(_ raw: Any, minutes: Int) -> UsageWindow? {
        guard let info = raw as? [String: Any],
            let number = info["utilization"] as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        var reset: Date?
        if let raw = info["resets_at"], !(raw is NSNull) {
            guard let text = raw as? String, let date = parseDate(text),
                date.timeIntervalSince1970 > 0
            else { return nil }
            reset = date
        }
        return UsageWindow(validatedPercent: number.doubleValue, windowMinutes: minutes, resetsAt: reset)
    }

    /// ISO 8601 with or without fractional seconds (Claude Code sends
    /// microseconds, e.g. `2026-10-08T10:59:59.553644+00:00`).
    static func parseDate(_ text: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }

    /// Starts Claude Code in stream-json mode, asks `get_usage` and returns
    /// the windows, or nil on any failure, through `QuotaChildProcess` (own
    /// process group, deadline-bound reads, the whole group always ended).
    /// `workingDirectory` should be `probeDirectory(home:)`, so the roster
    /// entry of the probe is recognizable.
    public static func read(
        executablePath: String,
        environment: [String: String],
        workingDirectory: URL,
        timeout: TimeInterval = ClaudeUsageQuota.defaultTimeout
    ) async -> Reading? {
        await QuotaChildProcess.run(
            executablePath: executablePath, arguments: arguments,
            environment: environment, workingDirectory: workingDirectory,
            input: requestLines(), timeout: timeout, classify: { classify($0) })
    }
}
