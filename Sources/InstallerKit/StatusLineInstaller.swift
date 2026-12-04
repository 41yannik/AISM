import Foundation

/// Registers the AISM status-line bridge in Claude Code's `settings.json`.
///
/// Claude Code runs one `statusLine` command with session JSON on stdin. The
/// bridge (`aism statusline`) keeps the subscription windows for the usage
/// scan and either prints a minimal line or, when the user already had a
/// status line, runs that command with the same stdin and prints its output
/// unchanged. The foreign command travels as a base64 token inside our own
/// command line, so uninstall can put it back exactly.
public enum StatusLineInstaller {
    public static let subcommand = "statusline"
    public static let wrapFlag = "--wrap"
    /// Executable names the bridge ships under: the stable relay copy, the
    /// app bundle binary and the development CLI.
    static let executableNames: Set<String> = ["aism-relay", "AISessionMonitor", "aism"]

    /// The status line names the same stable relay copy as the hooks, so a
    /// deleted or moved bundle cannot take the user's own status line down
    /// (2026-10-01). Without a stable copy it falls back to this binary.
    public static func bridgeExecutable(for relayInvocation: RelayInvocation) -> String {
        if URL(fileURLWithPath: relayInvocation.executable).lastPathComponent == StableRelay.fileName {
            return relayInvocation.executable
        }
        return CurrentExecutablePath.live()
    }

    public enum InstallerError: Error, Equatable {
        case settingsNotAnObject
        /// `statusLine` exists but is not an object with a string `command`.
        /// Nothing is written over a shape this installer does not understand.
        case malformedStatusLine
    }

    public struct Outcome: Equatable {
        public var changed: Bool
        public var backupURL: URL?

        public init(changed: Bool, backupURL: URL?) {
            self.changed = changed
            self.backupURL = backupURL
        }
    }

    public enum Status: Equatable {
        case installed(wrapsForeign: Bool)
        case missing
        case foreign
        case malformed
        case unreadable
    }

    /// The command line Claude Code will run.
    public static func command(executable: String, wrapping foreign: String? = nil) -> String {
        var parts = [shellQuoted(executable), subcommand]
        if let foreign, let token = wrapToken(foreign) {
            parts += [wrapFlag, token]
        }
        return parts.joined(separator: " ")
    }

    public static func wrapToken(_ command: String) -> String? {
        guard !command.isEmpty else { return nil }
        return Data(command.utf8).base64EncodedString()
    }

    public static func unwrapCommand(_ token: String) -> String? {
        guard let data = Data(base64Encoded: token),
            let command = String(data: data, encoding: .utf8),
            !command.isEmpty
        else { return nil }
        return command
    }

    public static func install(
        settingsURL: URL,
        executable: String,
        now: Date = Date(),
        isProduction: Bool = DevelopmentIsolationGuard.currentIsProduction(),
        allowRealProviders: Bool = DevelopmentIsolationGuard.cliAllowsRealProviders,
        realHome: URL? = DevelopmentIsolationGuard.realUserHome()
    ) throws -> Outcome {
        try DevelopmentIsolationGuard.requireWriteAllowed(
            to: settingsURL,
            isProduction: isProduction,
            allowRealProviders: allowRealProviders,
            realHome: realHome)
        var root = try readSettings(settingsURL)
        let target: [String: Any]
        switch classify(root["statusLine"], executable: executable) {
        case .absent:
            target = ["type": "command", "command": command(executable: executable)]
        case .ours(let entry, let wrapped):
            let desired = command(executable: executable, wrapping: wrapped)
            if entry["command"] as? String == desired {
                return Outcome(changed: false, backupURL: nil)
            }
            var updated = entry
            updated["command"] = desired
            target = updated
        case .foreign(let entry, let foreignCommand):
            var updated = entry
            updated["type"] = "command"
            updated["command"] = command(executable: executable, wrapping: foreignCommand)
            target = updated
        case .malformed:
            throw InstallerError.malformedStatusLine
        }
        root["statusLine"] = target
        let backupURL = try ManagedBackup.write(for: settingsURL, now: now)
        try HookInstaller.write(root, to: settingsURL)
        return Outcome(changed: true, backupURL: backupURL)
    }

    /// Restores a wrapped foreign command, or removes our entry. A foreign
    /// status line that was never wrapped is left alone.
    public static func uninstall(
        settingsURL: URL,
        executable: String,
        now: Date = Date(),
        isProduction: Bool = DevelopmentIsolationGuard.currentIsProduction(),
        allowRealProviders: Bool = DevelopmentIsolationGuard.cliAllowsRealProviders,
        realHome: URL? = DevelopmentIsolationGuard.realUserHome()
    ) throws -> Outcome {
        try DevelopmentIsolationGuard.requireWriteAllowed(
            to: settingsURL,
            isProduction: isProduction,
            allowRealProviders: allowRealProviders,
            realHome: realHome)
        var root = try readSettings(settingsURL)
        switch classify(root["statusLine"], executable: executable) {
        case .absent, .foreign:
            return Outcome(changed: false, backupURL: nil)
        case .malformed:
            throw InstallerError.malformedStatusLine
        case .ours(let entry, let wrapped):
            if let wrapped {
                var restored = entry
                restored["command"] = wrapped
                root["statusLine"] = restored
            } else {
                root.removeValue(forKey: "statusLine")
            }
            let backupURL = try ManagedBackup.write(for: settingsURL, now: now)
            try HookInstaller.write(root, to: settingsURL)
            return Outcome(changed: true, backupURL: backupURL)
        }
    }

    public static func status(settingsURL: URL, executable: String) -> Status {
        guard let root = try? readSettings(settingsURL) else { return .unreadable }
        switch classify(root["statusLine"], executable: executable) {
        case .absent: return .missing
        case .ours(_, let wrapped): return .installed(wrapsForeign: wrapped != nil)
        case .foreign: return .foreign
        case .malformed: return .malformed
        }
    }

    /// Preflight combined hook/status-line operations before either writes.
    public static func validate(settingsURL: URL, executable: String) throws {
        let root = try readSettings(settingsURL)
        if case .malformed = classify(root["statusLine"], executable: executable) {
            throw InstallerError.malformedStatusLine
        }
    }

    // MARK: - Classification

    enum Classification {
        case absent
        case ours([String: Any], wrapped: String?)
        case foreign([String: Any], command: String)
        case malformed
    }

    static func classify(_ value: Any?, executable: String) -> Classification {
        guard let value else { return .absent }
        guard let entry = value as? [String: Any],
            let command = entry["command"] as? String, !command.isEmpty,
            entry["type"] == nil || entry["type"] as? String == "command"
        else { return .malformed }
        guard let tokens = parsedShellTokens(command) else { return .malformed }
        let parsed = parseOurs(command, executable: executable)
        if parsed.ours { return .ours(entry, wrapped: parsed.wrapped) }
        if tokens.count >= 2, tokens[1].hasPrefix(subcommand),
            tokens[0] == executable || executableNames.contains(URL(fileURLWithPath: tokens[0]).lastPathComponent)
        {
            // Modified/ambiguous self-invocations are not foreign commands to
            // wrap recursively. Refuse them and preserve the original bytes.
            return .malformed
        }
        return .foreign(entry, command: command)
    }

    /// Own only complete canonical forms we emit. A shipped bundle may move;
    /// an arbitrary executable sharing a basename does not establish ownership.
    static func parseOurs(_ command: String, executable: String) -> (ours: Bool, wrapped: String?) {
        guard let tokens = parsedShellTokens(command),
            tokens.count == 2 || tokens.count == 4,
            tokens[1] == subcommand
        else { return (false, nil) }
        let first = tokens[0]
        let url = URL(fileURLWithPath: first)
        let directory = url.deletingLastPathComponent()
        let shippedBundle =
            executableNames.contains(url.lastPathComponent)
            && directory.lastPathComponent == "MacOS"
            && directory.deletingLastPathComponent().lastPathComponent == "Contents"
            && ["AISessionMonitor.app", "AI Session Monitor.app"].contains(
                directory.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent)
        guard first == executable || shippedBundle else { return (false, nil) }
        let wrapped: String?
        if tokens.count == 4 {
            guard tokens[2] == wrapFlag, let decoded = unwrapCommand(tokens[3]) else { return (false, nil) }
            wrapped = decoded
        } else {
            wrapped = nil
        }
        guard command == Self.command(executable: first, wrapping: wrapped) else { return (false, nil) }
        return (true, wrapped)
    }

    static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Minimal POSIX tokenizer: whitespace splits, single quotes group, the
    /// `'\''` idiom yields a literal quote. Enough for the commands this
    /// installer writes and reads back.
    static func shellTokens(_ command: String) -> [String] {
        parsedShellTokens(command) ?? []
    }

    static func parsedShellTokens(_ command: String) -> [String]? {
        var tokens: [String] = []
        var current = ""
        var quote: Character?
        var hasToken = false
        var iterator = command.makeIterator()
        while let character = iterator.next() {
            if let currentQuote = quote {
                if character == currentQuote {
                    quote = nil
                } else if currentQuote == "\"", character == "\\" {
                    guard let next = iterator.next() else { return nil }
                    current.append(next)
                } else {
                    current.append(character)
                }
            } else if character == "'" || character == "\"" {
                quote = character
                hasToken = true
            } else if character == "\\" {
                guard let next = iterator.next() else { return nil }
                current.append(next)
                hasToken = true
            } else if character.isWhitespace {
                if hasToken {
                    tokens.append(current)
                    current = ""
                    hasToken = false
                }
            } else {
                current.append(character)
                hasToken = true
            }
        }
        guard quote == nil else { return nil }
        if hasToken { tokens.append(current) }
        return tokens
    }

    private static func readSettings(_ url: URL) throws -> [String: Any] {
        do {
            return try HookInstaller.readSettings(url)
        } catch HookInstaller.InstallerError.settingsNotAnObject {
            throw InstallerError.settingsNotAnObject
        }
    }
}
