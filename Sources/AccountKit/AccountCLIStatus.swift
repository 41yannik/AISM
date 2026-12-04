import Foundation
import DomainCore

/// Parses the documented sign-in status commands. Only a fixed plan label
/// survives; e-mail, organisation and every other field are dropped.
public enum AccountCLIStatusParser {
    /// `claude auth status`: JSON, exit 0 when signed in, 1 when not.
    public static func claude(exitCode: Int32, stdout: String) -> AccountSignInState {
        claudeStatus(exitCode: exitCode, stdout: stdout).state
    }

    /// The sign-in state and the method Claude Code reported for its root,
    /// as a fixed enum (ADR-020 amendment 2026-10-09). `configDirectory`,
    /// e-mail, organization and every other field are dropped here.
    public static func claudeStatus(exitCode: Int32, stdout: String) -> ClaudeAuthStatus {
        guard let data = stdout.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let loggedIn = object["loggedIn"] as? Bool
        else {
            // Only a stated "not logged in" signs out; a crashed or empty answer
            // proves nothing (a sign-in stays until the client says otherwise).
            let saysSignedOut = exitCode == 1 && stdout.lowercased().contains("not logged in")
            return ClaudeAuthStatus(state: saysSignedOut ? .signedOut : .checkFailed, method: .none)
        }
        let method = ClaudeAuthMethod(raw: object["authMethod"] as? String)
        guard loggedIn else { return ClaudeAuthStatus(state: .signedOut, method: method) }
        guard exitCode == 0 else { return ClaudeAuthStatus(state: .checkFailed, method: method) }
        return ClaudeAuthStatus(
            state: .signedIn(plan: claudePlanLabel(object["subscriptionType"] as? String)),
            method: method)
    }

    static func claudePlanLabel(_ raw: String?) -> String? {
        switch raw?.lowercased() {
        case "pro": return "Pro"
        case "max": return "Max"
        case "team": return "Team"
        case "enterprise": return "Enterprise"
        case "free": return "Free"
        default: return nil
        }
    }

    /// `codex login status`: "Logged in using ChatGPT" or "… an API key",
    /// "Not logged in" with a non-zero exit. Codex writes this line to
    /// stderr (verified with codex-cli 0.159.2 on 2026-10-01); reading stdout
    /// alone left every signed-in Codex at "Wird geprüft …".
    public static func codex(exitCode: Int32, stdout: String, stderr: String = "") -> AccountSignInState {
        let text = (stdout + "\n" + stderr).lowercased()
        if exitCode == 0, text.contains("logged in"), !text.contains("not logged in") {
            if text.contains("chatgpt") { return .signedIn(plan: "ChatGPT") }
            if text.contains("api key") { return .signedIn(plan: "API-Schlüssel") }
            return .signedIn(plan: nil)
        }
        // Only Codex's own wording means signed out; any other failure is a
        // failed check, never "signed out" (ADR-021 decision 2, plan F3).
        if text.contains("not logged in") { return .signedOut }
        return .checkFailed
    }

    /// `mimo providers whoami --pure`: MiMo looks up its `xiaomi` credential
    /// locally (no network) and prints "Provider: MiMo" plus a user id or the
    /// credential type when one exists, otherwise "Not logged in. …". Read
    /// in memory only: the parser looks for these two markers and keeps
    /// nothing else, so the user id never leaves this function. The exit code
    /// of "Not logged in" is not documented, so that wording wins over it.
    public static func mimo(exitCode: Int32, stdout: String, stderr: String = "") -> AccountSignInState {
        let text = (stdout + "\n" + stderr).lowercased()
        if text.contains("not logged in") { return .signedOut }
        if exitCode == 0, text.contains("provider: mimo") { return .signedIn(plan: nil) }
        return .checkFailed
    }

    /// `cursor-agent status`: prints "Logged in as <email>" when signed in or
    /// "Not logged in" / "Logged out" when not. E-mail and user identity are
    /// discarded immediately; only signed-in vs signed-out survives.
    public static func cursorAgent(
        exitCode: Int32, stdout: String, stderr: String = ""
    ) -> AccountSignInState {
        let text = (stdout + "\n" + stderr).lowercased()
        if text.contains("not logged in") || text.contains("logged out")
            || text.contains("not authenticated")
        {
            return .signedOut
        }
        if exitCode == 0,
            text.contains("logged in") || text.contains("authenticated as")
        {
            return .signedIn(plan: nil)
        }
        return .checkFailed
    }

    /// `agy models`: exit 0 needs a working sign-in. Signed out it exits 1
    /// with "Please sign in"; a timeout or network error proves nothing.
    public static func antigravity(
        exitCode: Int32, stdout: String, stderr: String = ""
    ) -> AccountSignInState {
        let text = (stdout + "\n" + stderr).lowercased()
        let asksForSignIn = text.contains("please sign in")
        if exitCode == 0 {
            // One `id<TAB>name` line per model; anything else proves nothing,
            // and a wrong yes would let `/usage` open the browser.
            let lines = stdout.split(whereSeparator: \.isNewline)
            let isList =
                !lines.isEmpty && !asksForSignIn
                && lines.allSatisfy { line in
                    let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                    return fields.count == 2 && !fields[0].isEmpty
                        && !fields[0].contains(where: \.isWhitespace)
                        && !fields[1].allSatisfy(\.isWhitespace)
                }
            return isList ? .signedIn(plan: nil) : .checkFailed
        }
        return asksForSignIn ? .signedOut : .checkFailed
    }

    /// `opencode auth list`: lists configured provider credentials locally.
    /// Keeps only whether at least one credential is present; provider names,
    /// e-mails, and keys are never retained.
    ///
    /// Strips ANSI escape sequences and `@clack/prompts` box-drawing gutters
    /// (`│`, `├`, `└`, `┌`) before matching so colored or framed output parses
    /// reliably without false positives on prose mentioning "api" or "oauth"
    /// (D-10).
    public static func openCodeAuthList(
        exitCode: Int32, stdout: String, stderr: String = ""
    ) -> AccountSignInState {
        let cleanStdout = stripANSI(stdout)
        let cleanStderr = stripANSI(stderr)
        let text = (cleanStdout + "\n" + cleanStderr).lowercased()
        if text.contains("no credentials") || text.contains("0 credentials")
            || text.contains("not logged in") || text.contains("no providers configured")
        {
            return .signedOut
        }
        if exitCode == 0 {
            let lines = cleanStdout.components(separatedBy: .newlines)
                .map { stripBoxPrefix($0) }
                .filter { !$0.isEmpty }
            let hasCredentialEntry = lines.contains { isOpenCodeCredentialLine($0) }
            if hasCredentialEntry {
                return .signedIn(plan: nil)
            }
        }
        return .checkFailed
    }

    private static func stripANSI(_ raw: String) -> String {
        raw.replacingOccurrences(
            of: #"\x{001B}\[[0-9;?]*[ -/]*[@-~]"#,
            with: "",
            options: .regularExpression)
    }

    private static func stripBoxPrefix(_ line: String) -> String {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        while let first = trimmed.first, "│├└┌─".contains(first) {
            trimmed.removeFirst()
            trimmed = trimmed.trimmingCharacters(in: .whitespaces)
        }
        return trimmed
    }

    private static func isOpenCodeCredentialLine(_ line: String) -> Bool {
        if line.hasPrefix("●") || line.hasPrefix("•") {
            let rest = line.dropFirst().trimmingCharacters(in: .whitespaces)
            return !rest.isEmpty
        }
        let tokens = line.lowercased().split(whereSeparator: \.isWhitespace)
        guard tokens.count >= 2, let last = tokens.last else { return false }
        let normalizedLast = last.trimmingCharacters(in: CharacterSet(charactersIn: "()[]"))
        return normalizedLast == "oauth" || normalizedLast == "api"
    }
}

/// What `claude auth status` said about its root: the state and the
/// method, nothing else.
public struct ClaudeAuthStatus: Equatable, Sendable {
    public var state: AccountSignInState
    public var method: ClaudeAuthMethod

    public init(state: AccountSignInState, method: ClaudeAuthMethod) {
        self.state = state
        self.method = method
    }
}

/// The `authMethod` of `claude auth status`, mapped to a fixed set. The
/// raw string never leaves the parser: a value outside this set reads
/// `.unknown`, a missing one `.none`.
public enum ClaudeAuthMethod: Equatable, Sendable {
    /// A claude.ai subscription sign-in (`claude auth login`).
    case claudeAI
    /// An API key or Console sign-in (`claude auth login --console`).
    case apiKey
    /// A key the client's `apiKeyHelper` supplies.
    case apiKeyHelper
    /// Signed out (`"none"`) or no field at all.
    case none
    /// A value this version does not know. Named, never shown.
    case unknown

    init(raw: String?) {
        switch raw?.lowercased() {
        case nil, "none": self = .none
        case "claude.ai", "claudeai": self = .claudeAI
        case "api_key", "apikey", "console": self = .apiKey
        case "api_key_helper", "apikeyhelper": self = .apiKeyHelper
        default: self = .unknown
        }
    }
}
