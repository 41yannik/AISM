import Foundation
import DomainCore

/// The current Codex rate-limit windows, asked from Codex itself through
/// `codex app-server` and its JSON-RPC method `account/rateLimits/read`
/// (owner decision 2026-10-07, ADR-021 amendment). Codex answers with its own
/// credential; AISM reads no token and makes no network call itself.
///
/// Only the window numbers and the allowlisted plan survive the parser.
/// `JSONSerialization` parses the whole answer line transiently; everything
/// else in it (account ID, per-limit maps, credit and upsell fields) is never
/// kept, stored, logged or shown. Any doubt fails closed: the caller then
/// falls back to the local rollout sources.
public enum CodexAppServerQuota {
    public struct Reading: Equatable, Sendable {
        /// Valid windows only, sorted by length. Never empty.
        public var windows: [UsageWindow]
        /// Codex's plan, mapped onto the `CodexPlan` allowlist; nil for any
        /// other value.
        public var plan: CodexPlan?

        public init(windows: [UsageWindow], plan: CodexPlan?) {
            self.windows = windows
            self.plan = plan
        }
    }

    /// What one stdout line means to the reader.
    typealias LineOutcome = QuotaChildProcess.LineOutcome<Reading>

    /// The JSON-RPC id of the rate-limit request.
    static let rateLimitRequestID = 1
    /// How long Codex gets to answer (it took 1.1 s when probed).
    public static let defaultTimeout: TimeInterval = 5
    /// How long Codex gets to leave after SIGTERM before it is killed.
    static let terminationGrace = QuotaChildProcess.terminationGrace

    /// The three JSON lines written to the app-server's stdin.
    static func requestLines(clientVersion: String) -> Data {
        let version = clientVersion.filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
        let lines = [
            #"{"id":0,"method":"initialize","params":{"clientInfo":{"name":"aism","version":"\#(version.isEmpty ? "0" : version)"}}}"#,
            #"{"method":"initialized"}"#,
            #"{"id":\#(rateLimitRequestID),"method":"account/rateLimits/read"}"#,
        ]
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    /// The windows and plan of an `account/rateLimits/read` answer, or nil
    /// for any other line, an error answer or an answer without a valid
    /// window.
    public static func parse(responseLine: String) -> Reading? {
        if case .answer(let reading) = classify(Data(responseLine.utf8)) { return reading }
        return nil
    }

    static func classify(_ line: Data) -> LineOutcome {
        guard let object = try? JSONSerialization.jsonObject(with: line),
            let envelope = object as? [String: Any],
            let id = integer(envelope["id"]), id == rateLimitRequestID
        else { return .unrelated }
        if let error = envelope["error"], !(error is NSNull) { return .answer(nil) }
        guard let result = envelope["result"] as? [String: Any],
            let limits = result["rateLimits"] as? [String: Any]
        else { return .answer(nil) }
        var windows: [UsageWindow] = []
        for key in ["primary", "secondary"] {
            // An absent or null window is allowed (some plans report only
            // one); a window that is present but unreadable makes the whole
            // answer doubtful (ADR-021 amendment 2026-10-07).
            guard let raw = limits[key], !(raw is NSNull) else { continue }
            // Two windows of the same length are not two windows: doubtful.
            guard let window = window(raw),
                !windows.contains(where: { $0.windowMinutes == window.windowMinutes })
            else { return .answer(nil) }
            windows.append(window)
        }
        guard !windows.isEmpty else { return .answer(nil) }
        windows.sort { $0.windowMinutes < $1.windowMinutes }
        return .answer(
            Reading(
                windows: Array(windows.prefix(UsageLedger.maxWindowsPerSession)),
                plan: CodexPlan(planType: limits["planType"] as? String)))
    }

    /// One present window, or nil when any of its fields is missing, mistyped
    /// or out of range. A reset Codex sent but AISM cannot read, or one at or
    /// before the epoch, is not "no reset": it invalidates the window, so the
    /// expired-window guard is never bypassed.
    private static func window(_ raw: Any) -> UsageWindow? {
        guard let info = raw as? [String: Any],
            let percent = number(info["usedPercent"]),
            let minutes = integer(info["windowDurationMins"]), minutes > 0
        else { return nil }
        let resets = info["resetsAt"]
        var resetSeconds: Int?
        if let resets, !(resets is NSNull) {
            guard let seconds = integer(resets), seconds > 0 else { return nil }
            resetSeconds = seconds
        }
        return UsageWindow(
            validatedPercent: percent, windowMinutes: minutes,
            resetsAtEpochSeconds: resetSeconds)
    }

    /// A JSON number that is not a boolean.
    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    /// A JSON number with an exact integer value.
    private static func integer(_ value: Any?) -> Int? {
        guard let double = number(value), double.rounded() == double,
            abs(double) < 1e15
        else { return nil }
        return Int(double)
    }

    // MARK: Launcher

    /// Starts `codex app-server`, asks for the rate limits and returns the
    /// answer, or nil on any failure, through `QuotaChildProcess` (own
    /// process group, deadline-bound reads, the whole group always ended).
    public static func read(
        executablePath: String,
        environment: [String: String],
        workingDirectory: URL? = nil,
        clientVersion: String,
        timeout: TimeInterval = CodexAppServerQuota.defaultTimeout
    ) async -> Reading? {
        await QuotaChildProcess.run(
            executablePath: executablePath, arguments: ["app-server"],
            environment: environment, workingDirectory: workingDirectory,
            input: requestLines(clientVersion: clientVersion), timeout: timeout,
            classify: { classify($0) })
    }
}
