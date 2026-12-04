import Foundation

/// Ownership-safe editor for Codex' `~/.codex/hooks.json` contract.
/// Only command handlers carrying AISM's fixed name are ever replaced or
/// removed. Unknown JSON fields and foreign handlers remain untouched.
public enum CodexHookInstaller {
    public static let marker = "aism-session-monitor"
    /// The Codex hook events AISM manages. Checked against Codex' own event
    /// list (`codex-rs/hooks/src/lib.rs`, CLI 0.159.2, 2026-10-01): Codex has
    /// no `PostToolUseFailure` (a Claude Code event, silently ignored by
    /// Codex), but it does fire `Interrupt` with `session_id` and `cwd`.
    public static let managedHookEvents = [
        "SessionStart",
        "UserPromptSubmit",
        "PermissionRequest",
        "PostToolUse",
        "Interrupt",
        "Stop",
        "SessionEnd",
    ]
    public static let timeoutSeconds = 3

    public struct Outcome: Equatable, Sendable {
        public var changed: Bool
        public var backupURL: URL?

        public init(changed: Bool, backupURL: URL?) {
            self.changed = changed
            self.backupURL = backupURL
        }
    }

    public enum InstallerError: Error, Equatable {
        case rootNotAnObject
        case malformedHooks
        case malformedFeaturesSetting
        case hooksDisabled
    }

    public enum InstallationStatus: Equatable, Sendable {
        case missing
        case partial(missing: [String])
        case complete
        case disabledGlobally
        case malformed
        case unreadable
    }

    public static func repair(
        hooksURL: URL,
        configURL: URL,
        relayInvocation: RelayInvocation,
        now: Date = Date()
    ) throws -> Outcome {
        guard try hooksAreEnabled(configURL: configURL) else {
            throw InstallerError.hooksDisabled
        }
        var root = try readRoot(hooksURL)
        let document = try validatedDocument(root)
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        let expected = managedHandler(relayInvocation)
        var changed = false

        for event in managedHookEvents {
            let entries = document.entries(for: event)
            var foundExpected = false
            var cleaned: [[String: Any]] = []
            for entry in entries {
                var updated = entry
                let inner = try validatedHandlers(entry)
                let kept = inner.filter { handler in
                    guard handler["name"] as? String == marker else { return true }
                    if !foundExpected && jsonEqual(handler, expected) {
                        foundExpected = true
                        return true
                    }
                    changed = true
                    return false
                }
                if kept.isEmpty && entry.count == 1 && entry["hooks"] != nil
                    && !inner.isEmpty
                {
                    changed = true
                    continue
                }
                if kept.count != inner.count { updated["hooks"] = kept }
                cleaned.append(updated)
            }
            if !foundExpected {
                cleaned.append(["hooks": [expected]])
                changed = true
            }
            if !jsonArrayEqual(entries, cleaned) {
                hooks[event] = cleaned
                changed = true
            }
        }

        // AISM handlers left under an event AISM no longer manages (for
        // example the dead `PostToolUseFailure` entry of older builds) are
        // removed. Foreign handlers under those events stay untouched.
        for (event, values) in document.events where !managedHookEvents.contains(event) {
            var cleaned: [[String: Any]] = []
            var eventChanged = false
            for var entry in values {
                let inner = try validatedHandlers(entry)
                let kept = inner.filter { $0["name"] as? String != marker }
                guard kept.count != inner.count else {
                    cleaned.append(entry)
                    continue
                }
                eventChanged = true
                if kept.isEmpty && entry.count == 1 && entry["hooks"] != nil { continue }
                entry["hooks"] = kept
                cleaned.append(entry)
            }
            guard eventChanged else { continue }
            changed = true
            if cleaned.isEmpty {
                hooks.removeValue(forKey: event)
            } else {
                hooks[event] = cleaned
            }
        }

        guard changed else { return Outcome(changed: false, backupURL: nil) }
        root["hooks"] = hooks
        let backup = try backUpIfPresent(hooksURL, now: now)
        try write(root, to: hooksURL)
        return Outcome(changed: true, backupURL: backup)
    }

    public static func uninstall(
        hooksURL: URL,
        now: Date = Date()
    ) throws -> Outcome {
        guard FileManager.default.fileExists(atPath: hooksURL.path) else {
            return Outcome(changed: false, backupURL: nil)
        }
        var root = try readRoot(hooksURL)
        let document = try validatedDocument(root)
        guard var hooks = root["hooks"] as? [String: Any] else {
            return Outcome(changed: false, backupURL: nil)
        }
        var changed = false
        for (event, values) in document.events {
            var cleaned: [[String: Any]] = []
            for var entry in values {
                let inner = entry["hooks"] as? [[String: Any]] ?? []
                let kept = inner.filter { $0["name"] as? String != marker }
                guard kept.count != inner.count else {
                    cleaned.append(entry)
                    continue
                }
                changed = true
                if kept.isEmpty && entry.count == 1 && entry["hooks"] != nil { continue }
                entry["hooks"] = kept
                cleaned.append(entry)
            }
            if cleaned.isEmpty {
                hooks.removeValue(forKey: event)
            } else {
                hooks[event] = cleaned
            }
        }
        guard changed else { return Outcome(changed: false, backupURL: nil) }
        if hooks.isEmpty {
            root.removeValue(forKey: "hooks")
        } else {
            root["hooks"] = hooks
        }
        let backup = try backUpIfPresent(hooksURL, now: now)
        try write(root, to: hooksURL)
        return Outcome(changed: true, backupURL: backup)
    }

    public static func status(
        hooksURL: URL,
        configURL: URL,
        relayInvocation: RelayInvocation
    ) -> InstallationStatus {
        do {
            guard try hooksAreEnabled(configURL: configURL) else {
                return .disabledGlobally
            }
            let root = try readRoot(hooksURL)
            guard root["hooks"] != nil else { return .missing }
            let document = try validatedDocument(root)
            let expected = managedHandler(relayInvocation)
            var missing: [String] = []
            for event in managedHookEvents {
                let handlers = document.entries(for: event).flatMap {
                    $0["hooks"] as? [[String: Any]] ?? []
                }
                if !handlers.contains(where: { jsonEqual($0, expected) }) {
                    missing.append(event)
                }
            }
            if missing.isEmpty { return .complete }
            if missing.count == managedHookEvents.count { return .missing }
            return .partial(missing: missing)
        } catch InstallerError.rootNotAnObject,
            InstallerError.malformedHooks,
            InstallerError.malformedFeaturesSetting
        {
            return .malformed
        } catch {
            return .unreadable
        }
    }

    public static func invocation(
        from relayInvocation: RelayInvocation
    ) -> RelayInvocation {
        RelayInvocation(
            executable: relayInvocation.executable,
            arguments: relayInvocation.arguments
                + ["--provider", "codex", "--codex-hook-response"])
    }

    private static func managedHandler(
        _ relayInvocation: RelayInvocation
    ) -> [String: Any] {
        [
            "name": marker,
            "type": "command",
            "command": invocation(from: relayInvocation).displayCommand,
            "timeout": timeoutSeconds,
        ]
    }

    private static func hooksAreEnabled(configURL: URL) throws -> Bool {
        guard FileManager.default.fileExists(atPath: configURL.path) else { return true }
        let text = try String(contentsOf: configURL, encoding: .utf8)
        var table = ""
        var found: Bool?
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line =
                rawLine.split(separator: "#", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespaces) ?? ""
            guard !line.isEmpty else { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                table = String(line.dropFirst().dropLast())
                    .trimmingCharacters(in: .whitespaces)
                continue
            }
            guard table == "features" else { continue }
            let parts = line.split(separator: "=", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard parts.first == "hooks" else { continue }
            guard parts.count == 2 else {
                throw InstallerError.malformedFeaturesSetting
            }
            guard found == nil else {
                throw InstallerError.malformedFeaturesSetting
            }
            switch parts[1] {
            case "true": found = true
            case "false": found = false
            default: throw InstallerError.malformedFeaturesSetting
            }
        }
        return found ?? true
    }

    private static func readRoot(_ url: URL) throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InstallerError.rootNotAnObject
        }
        return root
    }

    private static func validatedHandlers(
        _ entry: [String: Any]
    ) throws -> [[String: Any]] {
        guard let handlers = entry["hooks"] as? [[String: Any]] else {
            throw InstallerError.malformedHooks
        }
        return handlers
    }

    private static func validatedDocument(
        _ root: [String: Any]
    ) throws -> HookSchemaValidator.Document {
        do {
            return try HookSchemaValidator.validate(root: root)
        } catch is HookSchemaValidator.Failure {
            throw InstallerError.malformedHooks
        }
    }

    private static func backUpIfPresent(_ url: URL, now: Date) throws -> URL? {
        try ManagedBackup.write(for: url, now: now)
    }

    private static func write(_ root: [String: Any], to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let data = try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try OwnerOnlyModes.write(data, to: url)
    }

    private static func jsonEqual(
        _ lhs: [String: Any],
        _ rhs: [String: Any]
    ) -> Bool {
        NSDictionary(dictionary: lhs).isEqual(to: rhs)
    }

    private static func jsonArrayEqual(
        _ lhs: [[String: Any]],
        _ rhs: [[String: Any]]
    ) -> Bool {
        NSArray(array: lhs).isEqual(to: rhs)
    }
}
