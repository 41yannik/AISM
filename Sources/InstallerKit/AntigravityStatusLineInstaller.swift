import Foundation

/// Registers AISM's status-line bridge in `<home>/.gemini/antigravity-cli/settings.json`.
///
/// Managed only when `.gemini/antigravity-cli` exists; never creates that
/// directory. Any foreign `statusLine.command` is wrapped via `--wrap <base64>`
/// and restored on uninstall.
public enum AntigravityStatusLineInstaller {
    public static let provider = "antigravity"
    static let prevStackFlag = "--prev-stack"

    public enum OriginalStackWithDefault: Equatable, Sendable {
        case absent
        case value(Bool)

        var flagToken: String? {
            switch self {
            case .absent: return nil
            case .value(true): return "true"
            case .value(false): return "false"
            }
        }

        init?(flagToken: String) {
            switch flagToken {
            case "true": self = .value(true)
            case "false": self = .value(false)
            default: return nil
            }
        }

        init(rawValue: Any?) {
            if let bool = rawValue as? Bool {
                self = .value(bool)
            } else {
                self = .absent
            }
        }
    }

    public static func cliDirectory(home: URL) -> URL {
        home.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
    }

    public static func settingsURL(home: URL) -> URL {
        cliDirectory(home: home).appendingPathComponent("settings.json")
    }

    public static func isCLIDetected(home: URL) -> Bool {
        FileManager.default.fileExists(atPath: cliDirectory(home: home).path)
    }

    public static func command(
        executable: String,
        wrapping foreign: String? = nil,
        originalStackWithDefault: OriginalStackWithDefault = .absent
    ) -> String {
        var parts = [
            StatusLineInstaller.shellQuoted(executable),
            StatusLineInstaller.subcommand,
            "--provider",
            provider,
        ]
        if let foreign, let token = StatusLineInstaller.wrapToken(foreign) {
            parts += [StatusLineInstaller.wrapFlag, token]
            if let stackToken = originalStackWithDefault.flagToken {
                parts += [prevStackFlag, stackToken]
            }
        }
        return parts.joined(separator: " ")
    }

    public static func install(
        settingsURL: URL,
        executable: String,
        now: Date = Date(),
        isProduction: Bool = DevelopmentIsolationGuard.currentIsProduction(),
        allowRealProviders: Bool = DevelopmentIsolationGuard.cliAllowsRealProviders,
        realHome: URL? = DevelopmentIsolationGuard.realUserHome()
    ) throws -> StatusLineInstaller.Outcome {
        try DevelopmentIsolationGuard.requireWriteAllowed(
            to: settingsURL,
            isProduction: isProduction,
            allowRealProviders: allowRealProviders,
            realHome: realHome)
        var root = try readSettings(settingsURL)
        let target: [String: Any]
        switch classify(root["statusLine"], executable: executable) {
        case .absent:
            target = [
                "type": "command",
                "command": command(executable: executable),
                "enabled": true,
                "stack_with_default": true,
            ]
        case .ours(let entry, let wrapped, let originalStack):
            let desired = command(
                executable: executable, wrapping: wrapped, originalStackWithDefault: originalStack)
            if entry["command"] as? String == desired,
                entry["type"] as? String == "command",
                entry["enabled"] != nil,
                entry["stack_with_default"] as? Bool == true
            {
                return StatusLineInstaller.Outcome(changed: false, backupURL: nil)
            }
            var updated = entry
            updated["type"] = "command"
            updated["command"] = desired
            // A status line the user switched off stays off, like the hook group.
            if entry["enabled"] == nil { updated["enabled"] = true }
            updated["stack_with_default"] = true
            target = updated
        case .foreign(let entry, let foreignCommand):
            let originalStack = OriginalStackWithDefault(rawValue: entry["stack_with_default"])
            var updated = entry
            updated["type"] = "command"
            updated["command"] = command(
                executable: executable,
                wrapping: foreignCommand,
                originalStackWithDefault: originalStack)
            updated["enabled"] = true
            updated["stack_with_default"] = true
            target = updated
        case .malformed:
            throw StatusLineInstaller.InstallerError.malformedStatusLine
        }
        root["statusLine"] = target
        let backupURL = try ManagedBackup.write(for: settingsURL, now: now)
        try HookInstaller.write(root, to: settingsURL)
        return StatusLineInstaller.Outcome(changed: true, backupURL: backupURL)
    }

    public static func uninstall(
        settingsURL: URL,
        executable: String,
        now: Date = Date(),
        isProduction: Bool = DevelopmentIsolationGuard.currentIsProduction(),
        allowRealProviders: Bool = DevelopmentIsolationGuard.cliAllowsRealProviders,
        realHome: URL? = DevelopmentIsolationGuard.realUserHome()
    ) throws -> StatusLineInstaller.Outcome {
        try DevelopmentIsolationGuard.requireWriteAllowed(
            to: settingsURL,
            isProduction: isProduction,
            allowRealProviders: allowRealProviders,
            realHome: realHome)
        guard FileManager.default.fileExists(atPath: settingsURL.path) else {
            return StatusLineInstaller.Outcome(changed: false, backupURL: nil)
        }
        var root = try readSettings(settingsURL)
        switch classify(root["statusLine"], executable: executable) {
        case .absent, .foreign:
            return StatusLineInstaller.Outcome(changed: false, backupURL: nil)
        case .malformed:
            throw StatusLineInstaller.InstallerError.malformedStatusLine
        case .ours(let entry, let wrapped, let originalStack):
            if let wrapped {
                var restored = entry
                restored["command"] = wrapped
                switch originalStack {
                case .value(let previous):
                    restored["stack_with_default"] = previous
                case .absent:
                    restored.removeValue(forKey: "stack_with_default")
                }
                root["statusLine"] = restored
            } else {
                root.removeValue(forKey: "statusLine")
            }
            let backupURL = try ManagedBackup.write(for: settingsURL, now: now)
            try HookInstaller.write(root, to: settingsURL)
            return StatusLineInstaller.Outcome(changed: true, backupURL: backupURL)
        }
    }

    public static func status(settingsURL: URL, executable: String) -> StatusLineInstaller.Status {
        guard let root = try? readSettings(settingsURL) else { return .unreadable }
        switch classify(root["statusLine"], executable: executable) {
        case .absent: return .missing
        case .ours(let entry, let wrapped, _):
            guard entry["type"] as? String == "command",
                entry["enabled"] != nil,
                entry["stack_with_default"] as? Bool == true
            else { return .missing }
            return .installed(wrapsForeign: wrapped != nil)
        case .foreign: return .foreign
        case .malformed: return .malformed
        }
    }

    public static func validate(settingsURL: URL, executable: String) throws {
        let root = try readSettings(settingsURL)
        if case .malformed = classify(root["statusLine"], executable: executable) {
            throw StatusLineInstaller.InstallerError.malformedStatusLine
        }
    }

    private enum Classification {
        case absent
        case ours([String: Any], wrapped: String?, originalStack: OriginalStackWithDefault)
        case foreign([String: Any], command: String)
        case malformed
    }

    private static func classify(
        _ value: Any?,
        executable: String
    ) -> Classification {
        guard let value else { return .absent }
        guard let entry = value as? [String: Any],
            let command = entry["command"] as? String, !command.isEmpty,
            entry["type"] == nil || entry["type"] as? String == "command"
        else { return .malformed }
        guard let tokens = StatusLineInstaller.parsedShellTokens(command) else {
            return .malformed
        }
        let parsed = parseOurs(tokens: tokens, rawCommand: command, executable: executable)
        if parsed.ours {
            return .ours(entry, wrapped: parsed.wrapped, originalStack: parsed.originalStack)
        }
        if tokens.count >= 2, tokens[1].hasPrefix(StatusLineInstaller.subcommand),
            tokens[0] == executable
                || StatusLineInstaller.executableNames.contains(
                    URL(fileURLWithPath: tokens[0]).lastPathComponent)
        {
            return .malformed
        }
        return .foreign(entry, command: command)
    }

    private static func parseOurs(
        tokens: [String],
        rawCommand: String,
        executable: String
    ) -> (ours: Bool, wrapped: String?, originalStack: OriginalStackWithDefault) {
        guard tokens.count == 4 || tokens.count == 6 || tokens.count == 8,
            tokens[1] == StatusLineInstaller.subcommand,
            tokens[2] == "--provider",
            tokens[3] == provider
        else { return (false, nil, .absent) }
        let first = tokens[0]
        let url = URL(fileURLWithPath: first)
        let directory = url.deletingLastPathComponent()
        let shippedBundle =
            StatusLineInstaller.executableNames.contains(url.lastPathComponent)
            && directory.lastPathComponent == "MacOS"
            && directory.deletingLastPathComponent().lastPathComponent == "Contents"
            && ["AISessionMonitor.app", "AI Session Monitor.app"].contains(
                directory.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent)
        guard first == executable || shippedBundle else { return (false, nil, .absent) }
        let wrapped: String?
        let originalStack: OriginalStackWithDefault
        if tokens.count >= 6 {
            guard tokens[4] == StatusLineInstaller.wrapFlag,
                let decoded = StatusLineInstaller.unwrapCommand(tokens[5])
            else { return (false, nil, .absent) }
            wrapped = decoded
            if tokens.count == 8 {
                guard tokens[6] == prevStackFlag,
                    let parsedStack = OriginalStackWithDefault(flagToken: tokens[7])
                else { return (false, nil, .absent) }
                originalStack = parsedStack
            } else {
                originalStack = .absent
            }
        } else {
            wrapped = nil
            originalStack = .absent
        }
        guard
            rawCommand
                == Self.command(
                    executable: first,
                    wrapping: wrapped,
                    originalStackWithDefault: originalStack)
        else {
            return (false, nil, .absent)
        }
        return (true, wrapped, originalStack)
    }

    private static func readSettings(_ url: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw StatusLineInstaller.InstallerError.settingsNotAnObject
        }
        return root
    }
}
