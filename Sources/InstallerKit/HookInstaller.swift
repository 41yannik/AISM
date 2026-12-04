import Foundation

/// Merges the relay hook command into Claude Code's settings.json without
/// touching unrelated settings. Works on raw JSON objects so unknown keys
/// survive; a file it cannot parse is never overwritten.
public enum HookInstaller {

    public static let managedHookEvents = [
        "SessionStart", "UserPromptSubmit", "Notification", "PermissionRequest",
        "Stop", "StopFailure", "CwdChanged", "SessionEnd",
        // Claude Code has no dedicated event for "permission prompt answered";
        // a completed tool call tells the reducer the prompt is no longer
        // pending. See Reducer.swift's .toolCompleted case.
        "PostToolUse", "PostToolUseFailure",
    ]

    public struct Outcome: Equatable {
        public var changed: Bool
        public var backupURL: URL?

        public init(changed: Bool, backupURL: URL?) {
            self.changed = changed
            self.backupURL = backupURL
        }
    }

    public enum InstallerError: Error, Equatable {
        case settingsNotAnObject
        case malformedHooks
        /// The file owner switched every hook off. Adding entries anyway would
        /// write into a foreign configuration against its explicit instruction,
        /// and the entries could not fire in any case.
        case hooksDisabled
    }

    public static func install(
        settingsURL: URL,
        relayCommand: String,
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
        return try install(settingsURL: settingsURL, registration: .shell(relayCommand), now: now)
    }

    /// Validate both halves of combined settings mutations before any write.
    public static func validate(settingsURL: URL, permittingDisabled: Bool = false) throws {
        let root = try readSettings(settingsURL)
        if !permittingDisabled { try refuseIfHooksAreDisabled(root) }
        _ = try validatedDocument(root)
    }

    public static func install(
        settingsURL: URL,
        relayInvocation: RelayInvocation,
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
        return try install(settingsURL: settingsURL, registration: .exec(relayInvocation), now: now)
    }

    private static func install(
        settingsURL: URL,
        registration: RelayRegistration,
        now: Date
    ) throws -> Outcome {
        var root = try readSettings(settingsURL)
        try refuseIfHooksAreDisabled(root)
        let validated = try validatedDocument(root)
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        var changed = false
        for eventName in managedHookEvents {
            var entries = validated.entries(for: eventName)
            var eventChanged = false
            // Drop stale AISM forms that are not the exact target registration
            // so install() after a --socket migration never duplicates.
            let cleaned = removingAISMRelayHooks(from: entries, except: registration)
            if cleaned.removedAny {
                entries = cleaned.cleaned
                eventChanged = true
            }
            if !entries.contains(where: { entryMatches($0, registration: registration) }) {
                entries.append(["hooks": [registration.hookObject]])
                eventChanged = true
            }
            if eventChanged {
                hooks[eventName] = entries
                changed = true
            }
        }
        guard changed else { return Outcome(changed: false, backupURL: nil) }
        root["hooks"] = hooks
        let backupURL = try backUpIfPresent(settingsURL, now: now)
        try write(root, to: settingsURL)
        return Outcome(changed: true, backupURL: backupURL)
    }

    public static func uninstall(
        settingsURL: URL,
        relayCommand: String,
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
        return try uninstall(settingsURL: settingsURL, registration: .shell(relayCommand), now: now)
    }

    public static func uninstall(
        settingsURL: URL,
        relayInvocation: RelayInvocation,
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
        return try uninstall(settingsURL: settingsURL, registration: .exec(relayInvocation), now: now)
    }

    private static func uninstall(
        settingsURL: URL,
        registration: RelayRegistration,
        now: Date
    ) throws -> Outcome {
        // `registration` is unused for matching: uninstall removes every
        // registration recognized as AISM relay. Exact-match would leave old
        // zero-arg / no-socket forms behind after a --socket migration.
        _ = registration
        var root = try readSettings(settingsURL)
        guard root["hooks"] != nil else {
            return Outcome(changed: false, backupURL: nil)
        }
        let validated = try validatedDocument(root)
        guard var hooks = root["hooks"] as? [String: Any] else {
            throw InstallerError.malformedHooks
        }
        var changed = false
        for (eventName, entries) in validated.events {
            let cleaned = removingAISMRelayHooks(from: entries)
            guard cleaned.removedAny else { continue }
            changed = true
            if cleaned.cleaned.isEmpty {
                hooks.removeValue(forKey: eventName)
            } else {
                hooks[eventName] = cleaned.cleaned
            }
        }
        guard changed else { return Outcome(changed: false, backupURL: nil) }
        if hooks.isEmpty {
            root.removeValue(forKey: "hooks")
        } else {
            root["hooks"] = hooks
        }
        let backupURL = try backUpIfPresent(settingsURL, now: now)
        try write(root, to: settingsURL)
        return Outcome(changed: true, backupURL: backupURL)
    }

    /// Best-effort read-only check: does settings.json register our relay
    /// command on any managed hook event? Returns false on a missing or
    /// unreadable/malformed file.
    public static func isInstalled(settingsURL: URL, relayCommand: String) -> Bool {
        isInstalled(settingsURL: settingsURL, registration: .shell(relayCommand))
    }

    public static func isInstalled(settingsURL: URL, relayInvocation: RelayInvocation) -> Bool {
        isInstalled(settingsURL: settingsURL, registration: .exec(relayInvocation))
    }

    private static func isInstalled(settingsURL: URL, registration: RelayRegistration) -> Bool {
        guard let root = try? readSettings(settingsURL),
            let document = try? validatedDocument(root)
        else { return false }
        for eventName in managedHookEvents {
            if document.entries(for: eventName)
                .contains(where: { entryMatches($0, registration: registration) })
            {
                return true
            }
        }
        return false
    }

    /// Read-only scan: every distinct AISM relay command registered on a
    /// managed hook event. Order follows managedHookEvents, first occurrence
    /// wins. Missing or unreadable files read as "nothing installed".
    public static func installedRelayCommands(settingsURL: URL) -> [String] {
        guard let root = try? readSettings(settingsURL),
            let document = try? validatedDocument(root)
        else { return [] }
        return relayCommands(in: document)
    }

    private static func relayCommands(in document: HookSchemaValidator.Document) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for eventName in managedHookEvents {
            for entry in document.entries(for: eventName) {
                guard let inner = entry["hooks"] as? [[String: Any]] else {
                    continue
                }
                for hook in inner {
                    guard let registration = registration(from: hook),
                        registration.isAISMRelay,
                        seen.insert(registration.displayCommand).inserted
                    else { continue }
                    result.append(registration.displayCommand)
                }
            }
        }
        return result
    }

    /// A richer picture than `isInstalled`: which managed events are wired,
    /// which are missing, whether hooks are globally disabled, or the file is
    /// unreadable. Drives the onboarding/diagnostics "Repair integration" flow.
    public enum HookInstallationStatus: Equatable {
        case missing
        case partial(missing: [String], conflicting: [String])
        case complete
        case disabledGlobally
        case malformed
        case unreadable
    }

    public static func status(settingsURL: URL, relayCommand: String) -> HookInstallationStatus {
        status(settingsURL: settingsURL, registration: .shell(relayCommand))
    }

    public static func status(settingsURL: URL, relayInvocation: RelayInvocation) -> HookInstallationStatus {
        status(settingsURL: settingsURL, registration: .exec(relayInvocation))
    }

    private static func status(
        settingsURL: URL,
        registration: RelayRegistration
    ) -> HookInstallationStatus {
        do {
            let root = try readSettings(settingsURL)
            return status(in: root, registration: registration)
        } catch InstallerError.settingsNotAnObject,
            InstallerError.malformedHooks
        {
            return .malformed
        } catch {
            return .unreadable
        }
    }

    private static func status(
        in root: [String: Any],
        registration: RelayRegistration
    ) -> HookInstallationStatus {
        if root["disableAllHooks"] as? Bool == true { return .disabledGlobally }
        let document: HookSchemaValidator.Document
        do {
            document = try validatedDocument(root)
        } catch {
            return .malformed
        }
        var present: [String] = []
        var missing: [String] = []
        var conflicting: [String] = []
        for eventName in managedHookEvents {
            let entries = document.entries(for: eventName)
            if entries.contains(where: { entryMatches($0, registration: registration) }) {
                present.append(eventName)
            } else {
                missing.append(eventName)
                // A managed event occupied by foreign command entries but not ours.
                if !entries.isEmpty { conflicting.append(eventName) }
            }
        }
        if present.count == managedHookEvents.count { return .complete }
        if present.isEmpty { return .missing }
        return .partial(missing: missing, conflicting: conflicting)
    }

    public struct InstallationSnapshot: Equatable {
        public var status: HookInstallationStatus
        public var installedRelayCommands: [String]

        public init(status: HookInstallationStatus, installedRelayCommands: [String]) {
            self.status = status
            self.installedRelayCommands = installedRelayCommands
        }
    }

    public static func snapshot(
        settingsURL: URL,
        relayInvocation: RelayInvocation
    ) -> InstallationSnapshot {
        snapshot(settingsURL: settingsURL, registration: .exec(relayInvocation))
    }

    public static func snapshot(
        settingsURL: URL,
        relayCommand: String
    ) -> InstallationSnapshot {
        snapshot(settingsURL: settingsURL, registration: .shell(relayCommand))
    }

    private static func snapshot(
        settingsURL: URL,
        registration: RelayRegistration
    ) -> InstallationSnapshot {
        do {
            let root = try readSettings(settingsURL)
            let status = status(in: root, registration: registration)
            guard status != .malformed,
                let document = try? validatedDocument(root)
            else {
                return InstallationSnapshot(status: status, installedRelayCommands: [])
            }
            return InstallationSnapshot(
                status: status,
                installedRelayCommands: relayCommands(in: document))
        } catch InstallerError.settingsNotAnObject,
            InstallerError.malformedHooks
        {
            return InstallationSnapshot(status: .malformed, installedRelayCommands: [])
        } catch {
            return InstallationSnapshot(status: .unreadable, installedRelayCommands: [])
        }
    }

    /// Idempotent restore of the managed hook entries. Stale AISM relay
    /// commands are replaced; unrelated hooks, including other relay tools,
    /// remain byte-for-byte equivalent after JSON serialization.
    @discardableResult
    public static func repair(
        settingsURL: URL,
        relayCommand: String,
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
        return try repair(settingsURL: settingsURL, registration: .shell(relayCommand), now: now)
    }

    @discardableResult
    public static func repair(
        settingsURL: URL,
        relayInvocation: RelayInvocation,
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
        return try repair(settingsURL: settingsURL, registration: .exec(relayInvocation), now: now)
    }

    private static func repair(
        settingsURL: URL,
        registration: RelayRegistration,
        now: Date
    ) throws -> Outcome {
        var root = try readSettings(settingsURL)
        try refuseIfHooksAreDisabled(root)
        let validated = try validatedDocument(root)
        var hooks = root["hooks"] as? [String: Any] ?? [:]

        var changed = false
        for eventName in managedHookEvents {
            let entries = validated.entries(for: eventName)
            let installedAISMCommands = entries.flatMap { entry -> [RelayRegistration] in
                guard let inner = entry["hooks"] as? [[String: Any]] else { return [] }
                return inner.compactMap { hook in
                    guard let found = self.registration(from: hook), found.isAISMRelay else { return nil }
                    return found
                }
            }
            guard installedAISMCommands != [registration] else { continue }

            var cleanedEntries = removingAISMRelayHooks(from: entries).cleaned
            cleanedEntries.append(["hooks": [registration.hookObject]])
            hooks[eventName] = cleanedEntries
            changed = true
        }

        guard changed else { return Outcome(changed: false, backupURL: nil) }
        root["hooks"] = hooks
        let backupURL = try backUpIfPresent(settingsURL, now: now)
        try write(root, to: settingsURL)
        return Outcome(changed: true, backupURL: backupURL)
    }

    // MARK: Helpers

    /// Fail closed on the owner's global switch. `status()` has always reported
    /// `.disabledGlobally` for this, but the write paths ignored it, so an
    /// install or an automatic repair added entries to a configuration that had
    /// switched hooks off. Uninstall deliberately does not call this: removing
    /// our own entries moves toward what the flag asks for.
    private static func refuseIfHooksAreDisabled(_ root: [String: Any]) throws {
        if root["disableAllHooks"] as? Bool == true {
            throw InstallerError.hooksDisabled
        }
    }

    static func readSettings(_ url: URL) throws -> [String: Any] {
        // A missing file means "start fresh"; a present-but-unreadable file
        // (permissions, I/O) must abort so we never overwrite it blind.
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw InstallerError.settingsNotAnObject
        }
        return object
    }

    private enum RelayRegistration: Equatable {
        case shell(String)
        case exec(RelayInvocation)

        var hookObject: [String: Any] {
            switch self {
            case .shell(let command):
                return ["type": "command", "command": command]
            case .exec(let invocation):
                return [
                    "type": "command", "command": invocation.executable,
                    "args": invocation.arguments,
                ]
            }
        }

        var displayCommand: String {
            switch self {
            case .shell(let command): return command
            case .exec(let invocation): return invocation.displayCommand
            }
        }

        var isAISMRelay: Bool {
            let invocation: RelayInvocation?
            switch self {
            // Either a legacy `<app> relay` line or a bare path to the relay binary.
            case .shell(let command):
                invocation =
                    RelayInvocation.parsingLegacyCommand(command)
                    ?? RelayInvocation(executable: command, arguments: [])
            case .exec(let value):
                invocation = value
            }
            guard let invocation else { return false }
            // Strip a trailing `--socket <path>` pair so both the zero-arg
            // packaged form and the explicit-socket form count as ours.
            var arguments = invocation.arguments
            if arguments.count >= 2, arguments[arguments.count - 2] == "--socket" {
                arguments.removeLast(2)
            }
            let basename = URL(fileURLWithPath: invocation.executable).lastPathComponent.lowercased()
            switch basename {
            // The packaged app registers a dedicated relay binary, which takes
            // no subcommand. Missing this form made every repair append another
            // copy instead of recognizing the existing one.
            case "aism-relay":
                return arguments.isEmpty
            case "aism", "aisessionmonitor":
                return arguments == ["relay"]
            default:
                return false
            }
        }
    }

    /// Removes AISM relay hook objects from entry wrappers. Empty wrappers are
    /// dropped. When `except` is set, hooks that match that registration exactly
    /// are kept (used by install to drop only stale forms).
    private static func removingAISMRelayHooks(
        from entries: [[String: Any]],
        except: RelayRegistration? = nil
    ) -> (cleaned: [[String: Any]], removedAny: Bool) {
        var cleanedEntries: [[String: Any]] = []
        var removedAny = false
        for entry in entries {
            guard let inner = entry["hooks"] as? [[String: Any]] else {
                cleanedEntries.append(entry)
                continue
            }
            let kept = inner.filter { hook in
                guard let found = self.registration(from: hook), found.isAISMRelay else {
                    return true
                }
                if let except, found == except {
                    return true
                }
                removedAny = true
                return false
            }
            if kept.isEmpty {
                if !inner.isEmpty { removedAny = true }
                continue
            }
            if kept.count != inner.count { removedAny = true }
            var cleanedEntry = entry
            cleanedEntry["hooks"] = kept
            cleanedEntries.append(cleanedEntry)
        }
        return (cleanedEntries, removedAny)
    }

    private static func entryMatches(
        _ entry: [String: Any],
        registration: RelayRegistration
    ) -> Bool {
        guard let inner = entry["hooks"] as? [[String: Any]] else { return false }
        return inner.contains { self.registration(from: $0) == registration }
    }

    private static func registration(from hook: [String: Any]) -> RelayRegistration? {
        guard hook["type"] as? String == "command",
            let command = hook["command"] as? String
        else { return nil }
        if let args = hook["args"] as? [String] {
            return .exec(RelayInvocation(executable: command, arguments: args))
        }
        return .shell(command)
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

    /// Copy, not move: settings must stay intact if the write that follows
    /// fails. Bounding and the identical-content skip live in `ManagedBackup`,
    /// shared with the other two installers.
    private static func backUpIfPresent(_ url: URL, now: Date) throws -> URL? {
        try ManagedBackup.write(for: url, now: now)
    }

    static func write(_ object: [String: Any], to url: URL) throws {
        let parentDir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parentDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parentDir.path)
        let data = try JSONSerialization.data(
            withJSONObject: object,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        try OwnerOnlyModes.write(data, to: url)
    }
}
