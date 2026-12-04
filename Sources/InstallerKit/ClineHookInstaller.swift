import Darwin
import Foundation

/// Installs owner-only executable hook scripts into Cline's `~/.cline/hooks/`
/// directory.
///
/// Each script extracts only allowlisted metadata fields from Cline's stdin JSON
/// and pipes canonical event JSON to `aism relay --provider cline`, discarding
/// prompts, parameters, results, and message bodies. Backups live beside, never
/// inside, `~/.cline/hooks/`.
public enum ClineHookInstaller {
    public static let provider = "cline"
    public static let marker = "aism-session-monitor-cline-hook"
    public static let managedHookNames = [
        "TaskStart",
        "UserPromptSubmit",
        "TaskComplete",
        "TaskCancel",
    ]
    private static let retiredManagedHookNames = ["PostToolUse"]

    public enum Outcome: Equatable {
        case changed(backup: URL?)
        case unchanged
        case foreign
        case missing
    }

    public enum InstallerError: Error {
        case unreadable
        case unsafeBackupDirectory
    }

    public static func hooksDirectory(home: URL) -> URL {
        home.appendingPathComponent(".cline/hooks", isDirectory: true)
    }

    public static func backupDirectory(forHooksDirectory hooksDirectory: URL) -> URL {
        hooksDirectory.deletingLastPathComponent()
            .appendingPathComponent("aism-hook-backups", isDirectory: true)
    }

    public static func isDetected(hooksDirectory: URL) -> Bool {
        let clineHome = hooksDirectory.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: hooksDirectory.path)
            || FileManager.default.fileExists(atPath: clineHome.path)
        {
            return true
        }
        let configuredRoot = clineHome.deletingLastPathComponent().standardizedFileURL
        let actualHome = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        guard configuredRoot == actualHome else { return false }
        return ProviderVersionDetector.executablePath(named: "cline") != nil
    }

    public static func scriptContent(
        hookName: String,
        relayInvocation: RelayInvocation
    ) -> String {
        let command =
            [relayInvocation.executable] + relayInvocation.arguments + [
                "--provider", provider,
            ]
        let arrayLiteral = "[" + command.map(pythonQuoted).joined(separator: ", ") + "]"
        return """
            #!/usr/bin/env python3
            # \(marker)
            import json
            import subprocess
            import sys

            RELAY_CMD = \(arrayLiteral)
            HOOK_NAME = \(pythonQuoted(hookName))
            HOOK_MAP = {
                "agent_start": "SessionStart",
                "prompt_submit": "UserPromptSubmit",
                "agent_end": "Stop",
                "agent_error": "StopFailure",
                "agent_abort": "Interrupt",
                "session_shutdown": "SessionEnd",
            }
            FALLBACK_MAP = {
                "TaskStart": "SessionStart",
                "UserPromptSubmit": "UserPromptSubmit",
                "TaskComplete": "Stop",
                "TaskCancel": "Interrupt",
            }


            def main():
                raw_bytes = sys.stdin.buffer.read(65537)
                if not raw_bytes or len(raw_bytes) > 65536:
                    return 0
                raw = raw_bytes.decode("utf-8", errors="replace")
                if not raw.strip():
                    return 0
                try:
                    data = json.loads(raw)
                except Exception:
                    return 0
                if not isinstance(data, dict):
                    return 0

                raw_hook = data.get("hookName")
                if isinstance(raw_hook, str) and raw_hook:
                    event_name = HOOK_MAP.get(raw_hook)
                else:
                    event_name = FALLBACK_MAP.get(HOOK_NAME)
                if not event_name:
                    return 0

                session_id = data.get("taskId")
                if not isinstance(session_id, str) or not session_id:
                    ctx = data.get("sessionContext")
                    if isinstance(ctx, dict):
                        root_sid = ctx.get("rootSessionId")
                        if isinstance(root_sid, str) and root_sid:
                            session_id = root_sid
                if not isinstance(session_id, str) or not session_id:
                    return 0

                cwd = None
                ws_info = data.get("workspaceInfo")
                if isinstance(ws_info, dict):
                    rp = ws_info.get("rootPath")
                    if isinstance(rp, str) and rp:
                        cwd = rp
                if not cwd:
                    roots = data.get("workspaceRoots")
                    if isinstance(roots, list) and roots and isinstance(roots[0], str) and roots[0]:
                        cwd = roots[0]
                if not cwd:
                    c = data.get("cwd")
                    if isinstance(c, str) and c:
                        cwd = c

                out = {"hook_event_name": event_name, "session_id": session_id}
                if cwd:
                    out["cwd"] = cwd
                agent_id = data.get("agent_id")
                if isinstance(agent_id, str) and agent_id:
                    out["agent_id"] = agent_id
                parent_agent_id = data.get("parent_agent_id")
                if isinstance(parent_agent_id, str) and parent_agent_id:
                    out["parent_agent_id"] = parent_agent_id

                try:
                    subprocess.run(
                        RELAY_CMD,
                        input=json.dumps(out).encode("utf-8"),
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                        timeout=5,
                        check=False,
                    )
                except subprocess.TimeoutExpired:
                    return 0
                return 0


            if __name__ == "__main__":
                sys.exit(main())
            """
    }

    public static func install(
        hooksDirectory: URL,
        relayInvocation: RelayInvocation,
        now: Date = Date(),
        isProduction: Bool = DevelopmentIsolationGuard.currentIsProduction(),
        allowRealProviders: Bool = DevelopmentIsolationGuard.cliAllowsRealProviders,
        realHome: URL? = DevelopmentIsolationGuard.realUserHome()
    ) throws -> Outcome {
        for name in managedHookNames {
            let scriptURL = hooksDirectory.appendingPathComponent(name)
            try DevelopmentIsolationGuard.requireWriteAllowed(
                to: scriptURL,
                isProduction: isProduction,
                allowRealProviders: allowRealProviders,
                realHome: realHome)
            guard isSafeManagedPath(scriptURL) else { return .foreign }
            if FileManager.default.fileExists(atPath: scriptURL.path) {
                let text = try readMarkerText(at: scriptURL)
                guard text.contains(marker) else { return .foreign }
            }
        }

        try FileManager.default.createDirectory(
            at: hooksDirectory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: hooksDirectory.path)

        var anyChanged = false
        var lastBackup: URL?
        for name in managedHookNames {
            let scriptURL = hooksDirectory.appendingPathComponent(name)
            let expected = scriptContent(hookName: name, relayInvocation: relayInvocation)
            if FileManager.default.fileExists(atPath: scriptURL.path) {
                let snapshot = try Data(contentsOf: scriptURL)
                guard let decoded = String(data: snapshot, encoding: .utf8),
                    decoded.contains(marker)
                else { return .foreign }
                let mode = (try? FileManager.default.attributesOfItem(atPath: scriptURL.path)[.posixPermissions] as? NSNumber)?.intValue
                if decoded == expected, mode == 0o700 {
                    continue
                }
                let archive = try prepareBackupDirectory(forHooksDirectory: hooksDirectory)
                lastBackup = try ManagedBackup.write(
                    for: scriptURL,
                    now: now,
                    replacementData: snapshot,
                    backupDirectory: archive)
            }
            try OwnerOnlyModes.write(Data(expected.utf8), to: scriptURL, mode: 0o700)
            anyChanged = true
        }
        for retired in retiredManagedHookNames {
            let retiredURL = hooksDirectory.appendingPathComponent(retired)
            guard isSafeManagedPath(retiredURL),
                FileManager.default.fileExists(atPath: retiredURL.path),
                let text = try? readMarkerText(at: retiredURL),
                text.contains(marker)
            else { continue }
            try DevelopmentIsolationGuard.requireWriteAllowed(
                to: retiredURL,
                isProduction: isProduction,
                allowRealProviders: allowRealProviders,
                realHome: realHome)
            try FileManager.default.removeItem(at: retiredURL)
            anyChanged = true
        }
        return anyChanged ? .changed(backup: lastBackup) : .unchanged
    }

    public static func status(
        hooksDirectory: URL,
        relayInvocation: RelayInvocation
    ) -> ProviderConfigurationState {
        for name in managedHookNames {
            let scriptURL = hooksDirectory.appendingPathComponent(name)
            guard isSafeManagedPath(scriptURL) else { return .blocked }
            guard FileManager.default.fileExists(atPath: scriptURL.path) else {
                return .missing
            }
            guard let text = try? String(contentsOf: scriptURL, encoding: .utf8) else {
                return .blocked
            }
            guard text.contains(marker) else { return .blocked }
            guard text == scriptContent(hookName: name, relayInvocation: relayInvocation) else {
                return .missing
            }
        }
        return .configured
    }

    public static func uninstall(
        hooksDirectory: URL,
        isProduction: Bool = DevelopmentIsolationGuard.currentIsProduction(),
        allowRealProviders: Bool = DevelopmentIsolationGuard.cliAllowsRealProviders,
        realHome: URL? = DevelopmentIsolationGuard.realUserHome()
    ) throws -> Outcome {
        for name in managedHookNames {
            let scriptURL = hooksDirectory.appendingPathComponent(name)
            try DevelopmentIsolationGuard.requireWriteAllowed(
                to: scriptURL,
                isProduction: isProduction,
                allowRealProviders: allowRealProviders,
                realHome: realHome)
            guard isSafeManagedPath(scriptURL) else { return .foreign }
            if FileManager.default.fileExists(atPath: scriptURL.path) {
                let text = try readMarkerText(at: scriptURL)
                guard text.contains(marker) else { return .foreign }
            }
        }

        var removedAny = false
        for name in managedHookNames {
            let scriptURL = hooksDirectory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: scriptURL.path) else { continue }
            try FileManager.default.removeItem(at: scriptURL)
            removedAny = true
        }
        for retired in retiredManagedHookNames {
            let retiredURL = hooksDirectory.appendingPathComponent(retired)
            guard isSafeManagedPath(retiredURL),
                FileManager.default.fileExists(atPath: retiredURL.path),
                let text = try? readMarkerText(at: retiredURL),
                text.contains(marker)
            else { continue }
            try DevelopmentIsolationGuard.requireWriteAllowed(
                to: retiredURL,
                isProduction: isProduction,
                allowRealProviders: allowRealProviders,
                realHome: realHome)
            try FileManager.default.removeItem(at: retiredURL)
            removedAny = true
        }
        return removedAny ? .changed(backup: nil) : .missing
    }

    private static func readMarkerText(at url: URL) throws -> String {
        do {
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) else {
                throw InstallerError.unreadable
            }
            return text
        } catch let error as InstallerError {
            throw error
        } catch {
            throw InstallerError.unreadable
        }
    }

    private static func isSafeManagedPath(_ url: URL) -> Bool {
        let paths = [
            url,
            url.deletingLastPathComponent(),
            url.deletingLastPathComponent().deletingLastPathComponent(),
        ]
        for path in paths {
            if let attributes = try? FileManager.default.attributesOfItem(atPath: path.path),
                attributes[.type] as? FileAttributeType == .typeSymbolicLink
            {
                return false
            }
        }
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) {
            return attributes[.type] as? FileAttributeType == .typeRegular
        }
        return true
    }

    private static func prepareBackupDirectory(forHooksDirectory hooksDirectory: URL) throws -> URL {
        let archive = backupDirectory(forHooksDirectory: hooksDirectory)
        if let attributes = try? FileManager.default.attributesOfItem(atPath: archive.path) {
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid(),
                let mode = attributes[.posixPermissions] as? NSNumber,
                mode.intValue & 0o077 == 0
            else { throw InstallerError.unsafeBackupDirectory }
        } else {
            try FileManager.default.createDirectory(
                at: archive,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        }
        return archive
    }

    private static func pythonQuoted(_ value: String) -> String {
        let escaped =
            value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(escaped)\""
    }
}
