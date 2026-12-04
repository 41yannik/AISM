import Foundation
import Darwin

/// Installs, repairs, reports and removes AISM's OpenCode plugin bridge.
///
/// OpenCode exposes a plugin event bus (versioned producer surface, observed
/// and documented). The managed plugin file is wholly AISM-owned — the same
/// ownership model as the Grok hook document: install writes the exact
/// expected content, status compares it, uninstall deletes it. A file at the
/// managed path that does not carry AISM's marker is foreign and is never
/// overwritten or deleted.
///
/// The plugin forwards content-free lifecycle events to the existing relay
/// stdin channel — the same wire contract every provider hook uses. It never
/// reads or sends any conversation content, and it sends no model token
/// except the structured `info.model.id` field OpenCode states with a session.
public enum OpenCodePluginInstaller {
    public static let pluginFileName = "aism-session-monitor.js"
    /// Bumped when the generated plugin content changes. A reconcile rewrites
    /// an installed plugin whose content differs, so an older version heals
    /// itself on the next unattended or explicit run.
    ///
    /// v5: verified user-message identity scopes terminal outcomes; idle and
    /// repeated busy cannot erase failure or interruption. Success requires a
    /// correlated completed assistant with explicit stop finish, then idle.
    public static let pluginVersion = 5

    private static let marker = "aism-session-monitor-plugin-marker"

    public enum Outcome {
        case changed(backup: URL?)
        case unchanged
        /// A file exists at the managed path but does not carry AISM's
        /// marker. It is not ours to touch.
        case foreign
        case missing
    }

    public enum InstallerError: Error {
        case unreadable
        case unsafeBackupDirectory
    }

    /// A client that loads plugins from OpenCode's event bus. Mirrors
    /// `AIProviderCatalog.openCodeFamily`; InstallerKit stays Foundation-only,
    /// and a consistency test keeps the two tables equal.
    public struct Client: Equatable, Sendable {
        public let providerID: String
        /// Home-relative configuration directory, e.g. `.config/opencode`.
        public let configDirectory: String

        public init(providerID: String, configDirectory: String) {
            self.providerID = providerID
            self.configDirectory = configDirectory
        }
    }

    public static let openCode = Client(
        providerID: "opencode", configDirectory: ".config/opencode")
    /// Xiaomi's OpenCode fork. Its binary carries the same plugin hooks
    /// (`chat.message`, `session.*`, `message.updated`, `permission.*`),
    /// checked against MiMo Code 0.1.15 on 2026-10-01.
    public static let mimoCode = Client(
        providerID: "mimo-code", configDirectory: ".config/mimocode")
    public static let clients = [openCode, mimoCode]

    /// The managed plugin path for a given home root (`~` or an isolated
    /// provider home in tests): `~/.config/opencode/plugins/aism-session-monitor.js`,
    /// or the same file under another client's configuration directory.
    public static func pluginURL(
        root: URL, client: Client = openCode
    ) -> URL {
        homeURL(root: root, client: client)
            .appendingPathComponent("plugins")
            .appendingPathComponent(pluginFileName)
    }

    /// The client home directory whose existence marks the client as
    /// detected: `~/.config/opencode` (or `~/.config/mimocode`).
    public static func homeURL(
        root: URL, client: Client = openCode
    ) -> URL {
        root.appendingPathComponent(client.configDirectory)
    }

    /// Builds the plugin content for one relay invocation. The invocation is
    /// embedded as JSON string literals, so no path can break out of the
    /// generated JavaScript. Without an explicit `--socket` argument the
    /// plugin calls the relay bare, which falls back to the same default
    /// socket path the CLI and app use.
    public static func pluginContent(
        relayInvocation: RelayInvocation, provider: String = openCode.providerID
    ) -> String {
        var relayArguments = ["--provider", provider]
        if let socket = relayInvocation.socketPathArgument {
            relayArguments += ["--socket", socket]
        }
        let relay = quoted(relayInvocation.executable)
        let arguments = quotedList(relayArguments)
        return """
            // \(marker) v\(pluginVersion)
            // AISessionMonitor lifecycle bridge for OpenCode-family clients.
            // Installed and owned by AISessionMonitor (AISM); AISM rewrites this
            // file in place on reconcile and removes it on uninstall. Manual
            // edits are replaced by the next reconcile.
            //
            // The plugin forwards content-free lifecycle events to the local AISM
            // relay over its stdin hook contract. It never reads or sends any
            // conversation content, and it carries no credential material.
            import { spawnSync } from "node:child_process";

            const AISM_RELAY = \(relay);
            const AISM_ARGS = \(arguments);

            function properties(event) {
              return (event && event.properties) || {};
            }

            function boundedID(value) {
              return typeof value === "string" && value.length > 0 && value.length <= 256
                ? value : null;
            }

            function sessionId(event) {
              const props = properties(event);
              const info = props.info || {};
              const declared = boundedID(props.sessionID || props.session_id);
              if (event.type === "message.updated") {
                const messageSession = boundedID(info.sessionID);
                return declared && declared !== messageSession ? null : messageSession;
              }
              if (["session.created", "session.updated", "session.deleted"].includes(event.type)) {
                const session = boundedID(info.id);
                return declared && declared !== session ? null : session;
              }
              return declared;
            }

            function directory(event) {
              if (!["session.created", "session.updated"].includes(event.type)) return null;
              const dir = (properties(event).info || {}).directory;
              return typeof dir === "string" && dir.length > 0 ? dir : null;
            }

            // One shared bound covers metadata and turn/outcome state. Evicted
            // sessions have no completion candidate, so an idle cannot invent one.
            const MAX_TRACKED_SESSIONS = 100;
            const sessions = new Map();
            function stateFor(sessionID) {
              if (!sessionID) return null;
              if (!sessions.has(sessionID)) {
                sessions.set(sessionID, { directory: null, model: null, turn: null,
                  outcome: null, unknownReported: false, created: false });
                if (sessions.size > MAX_TRACKED_SESSIONS) {
                  sessions.delete(sessions.keys().next().value);
                }
              }
              return sessions.get(sessionID);
            }
            function rememberDirectory(event) {
              const dir = directory(event);
              const state = stateFor(sessionId(event));
              if (state && dir) state.directory = dir;
            }
            function knownDirectory(event) {
              return sessions.get(sessionId(event))?.directory || null;
            }

            // Retain only the established structured session model field, never
            // message text, parts, tool arguments or configured model defaults.
            function modelField(event) {
              if (!["session.created", "session.updated"].includes(event.type)) return null;
              const info = properties(event).info || {};
              const model = info.model && info.model.id;
              return typeof model === "string" && model.length > 0
                ? { model: model } : null;
            }
            function rememberModel(event) {
              const field = modelField(event);
              const state = stateFor(sessionId(event));
              if (state && field) state.model = field.model;
            }
            function knownModel(event) {
              const model = sessions.get(sessionId(event))?.model;
              return model ? { model: model } : null;
            }

            function send(hookEventName, event, extra) {
              const sessionID = sessionId(event);
              if (!sessionID) return;
              const payload = Object.assign(
                { hook_event_name: hookEventName, session_id: sessionID },
                knownModel(event),
                extra || {});
              const cwd = directory(event) || knownDirectory(event);
              if (cwd) payload.cwd = cwd;
              try {
                spawnSync(AISM_RELAY, AISM_ARGS, {
                  input: JSON.stringify(payload),
                  timeout: 800,
                });
              } catch (_) {
                // Delivery is best effort; the relay spools what it receives.
              }
            }

            function terminal(state, event, outcome) {
              // A late explicit failure may correct an earlier success. Conflicting
              // failure/abort signals preserve the first known negative outcome.
              if (state.outcome && state.outcome !== "Stop") return;
              if (state.outcome === outcome) return;
              state.outcome = outcome;
              if (state.turn) state.turn.successCandidate = false;
              send(outcome, event);
            }
            function errorOutcome(error) {
              const name = error && error.name;
              if (!boundedID(name)) return null;
              return name === "MessageAbortedError" ? "Interrupt" : "StopFailure";
            }
            function userTurn(message, declaredSession, declaredMessage) {
              if (!message || message.role !== "user") return;
              const sessionID = boundedID(message.sessionID);
              const id = boundedID(message.id);
              const created = message.time && message.time.created;
              if (!sessionID || !id
                  || (declaredSession && declaredSession !== sessionID)
                  || (declaredMessage && declaredMessage !== id)) return;
              const state = stateFor(sessionID);
              if (!Number.isFinite(created)) {
                if (state.turn && state.turn.id !== id) state.turn.conflicted = true;
                return;
              }
              if (state.turn) {
                if (state.turn.id === id || created < state.turn.created) return;
                if (created === state.turn.created) {
                  state.turn.conflicted = true;
                  state.turn.successCandidate = false;
                  return;
                }
              }
              state.turn = { id, created, successCandidate: false, conflicted: false,
                assistantAt: null, assistantID: null };
              state.outcome = null;
              state.unknownReported = false;
              send("UserPromptSubmit", { type: "message.updated", properties: { info: message } });
            }
            function assistantUpdate(event, state) {
              const info = properties(event).info;
              const turn = state.turn;
              if (!info || info.role !== "assistant" || !turn || info.parentID !== turn.id) return;
              const id = boundedID(info.id);
              const created = info.time && info.time.created;
              if (!id || !Number.isFinite(created) || created < turn.created) return;
              const outcome = errorOutcome(info.error);
              if (outcome) { terminal(state, event, outcome); return; }
              if (state.outcome || turn.conflicted) return;
              if (turn.assistantAt !== null && created < turn.assistantAt) return;
              if (created === turn.assistantAt && id !== turn.assistantID) {
                turn.successCandidate = false;
                turn.assistantID = null;
                return;
              }
              turn.assistantAt = created;
              turn.assistantID = id;
              // OpenCode v1.18.25 prompt-loop finish excludes tool-calls/unknown.
              // Narrower bridge rule: only an explicit stop with finite completion
              // is a candidate, and native idle must still follow before Stop.
              turn.successCandidate = !info.error && info.finish === "stop"
                && Number.isFinite(info.time.completed) && info.time.completed >= created;
            }
            function unknown(event, state) {
              if (!state.outcome && !state.unknownReported) {
                state.unknownReported = true;
                send("StatusUnknown", event);
              }
            }
            function permission(event, state, hook) {
              if (state.outcome) return;
              if (state.turn && !state.turn.conflicted) send(hook, event);
              else unknown(event, state);
            }
            function idle(event, state) {
              if (!state.outcome && state.turn?.successCandidate && !state.turn.conflicted) {
                terminal(state, event, "Stop");
              } else {
                // Idle disproves ongoing work even when its outcome is unknown.
                unknown(event, state);
              }
            }

            const AIsmSessionMonitor = async () => ({
              "chat.message": async (input, output) => {
                if (!input || !output || !boundedID(input.sessionID)) return;
                if (input.messageID != null && !boundedID(input.messageID)) return;
                userTurn(output.message, input.sessionID, input.messageID);
              },
              event: async ({ event }) => {
                if (!event || typeof event.type !== "string") return;
                const props = properties(event);
                const sessionID = sessionId(event);
                if (!sessionID) return;
                const state = stateFor(sessionID);
                switch (event.type) {
                  case "session.created":
                    rememberDirectory(event);
                    rememberModel(event);
                    if (!state.created) {
                      state.created = true;
                      send("SessionStart", event, modelField(event));
                    }
                    break;
                  case "session.updated":
                    rememberDirectory(event);
                    rememberModel(event);
                    if (props.info && props.info.time && props.info.time.archived) {
                      send("SessionEnd", event);
                      sessions.delete(sessionID);
                    }
                    break;
                  case "message.updated":
                    // User updates may be historical replays after restart/eviction.
                    // v1.18.25 triggers chat.message before updateMessage; only that
                    // documented receive hook can establish or reset a user turn.
                    assistantUpdate(event, state);
                    break;
                  case "session.status":
                    if (props.status && props.status.type === "busy") {
                      if (!state.outcome && !state.turn) {
                        // Busy has no turn ID; after restart/eviction it must not
                        // clear a terminal outcome still retained by the monitor.
                        unknown(event, state);
                      } else if (!state.outcome && state.unknownReported) {
                        state.unknownReported = false;
                        send("UserPromptSubmit", event);
                      }
                    } else if (props.status && props.status.type === "idle") {
                      idle(event, state);
                    }
                    break;
                  case "session.idle":
                    idle(event, state);
                    break;
                  case "session.deleted":
                    send("SessionEnd", event);
                    sessions.delete(sessionID);
                    break;
                  case "session.error": {
                    // SDK session.error has no turn identity. Preserve its explicit
                    // negative outcome conservatively; a late old-turn error cannot
                    // be attributed exactly. Only a verified new user turn resets it.
                    const outcome = errorOutcome(props.error);
                    if (outcome) terminal(state, event, outcome);
                    else if (state.turn) state.turn.conflicted = true;
                    break;
                  }
                  case "permission.asked":
                  case "permission.updated":
                    permission(event, state, "PermissionRequest");
                    break;
                  case "permission.replied":
                    permission(event, state, "PermissionResult");
                    break;
                  default:
                    break;
                }
              },
            });

            export default AIsmSessionMonitor;
            export { AIsmSessionMonitor };
            """
    }

    private static func quoted(_ value: String) -> String {
        let escaped =
            value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func quotedList(_ values: [String]) -> String {
        "[" + values.map(quoted).joined(separator: ", ") + "]"
    }

    /// Future copies live beside, never inside, the provider's autoload directory.
    /// Historical adjacent copies require a separate reviewed byte-proof inventory;
    /// no marker-only historical relocation is performed by this installer.
    public static func backupDirectory(for plugin: URL) -> URL {
        plugin.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("aism-plugin-backups", isDirectory: true)
    }

    private static func isSafeManagedPath(_ url: URL) -> Bool {
        var paths = [
            url, url.deletingLastPathComponent(),
            url.deletingLastPathComponent().deletingLastPathComponent(),
        ]
        let config = paths[2].deletingLastPathComponent()
        if config.lastPathComponent == ".config" { paths.append(config) }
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

    private static func prepareBackupDirectory(for plugin: URL) throws -> URL {
        let archive = backupDirectory(for: plugin)
        if let attributes = try? FileManager.default.attributesOfItem(atPath: archive.path) {
            guard attributes[.type] as? FileAttributeType == .typeDirectory,
                (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid(),
                let mode = attributes[.posixPermissions] as? NSNumber,
                mode.intValue & 0o077 == 0
            else { throw InstallerError.unsafeBackupDirectory }
        } else {
            try FileManager.default.createDirectory(
                at: archive, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
        }
        return archive
    }

    /// Installs or repairs the managed plugin file.
    public static func install(
        at url: URL, relayInvocation: RelayInvocation, now: Date,
        provider: String = openCode.providerID,
        isProduction: Bool = DevelopmentIsolationGuard.currentIsProduction(),
        allowRealProviders: Bool = DevelopmentIsolationGuard.cliAllowsRealProviders,
        realHome: URL? = DevelopmentIsolationGuard.realUserHome()
    ) throws -> Outcome {
        try DevelopmentIsolationGuard.requireWriteAllowed(
            to: url,
            isProduction: isProduction,
            allowRealProviders: allowRealProviders,
            realHome: realHome)
        guard isSafeManagedPath(url) else { return .foreign }
        try migrateHistoricalBackupsIfNeeded(beside: url)
        let expected = pluginContent(relayInvocation: relayInvocation, provider: provider)
        var backup: URL?
        if FileManager.default.fileExists(atPath: url.path) {
            let snapshot: Data
            let existing: String
            do {
                snapshot = try Data(contentsOf: url)
                guard let decoded = String(data: snapshot, encoding: .utf8) else {
                    throw InstallerError.unreadable
                }
                existing = decoded
            } catch {
                throw InstallerError.unreadable
            }
            guard existing.contains(marker) else { return .foreign }
            if existing == expected { return .unchanged }
            let archive = try prepareBackupDirectory(for: url)
            backup = try ManagedBackup.write(
                for: url, now: now,
                replacementData: snapshot, backupDirectory: archive)
        }
        try write(expected, to: url)
        return .changed(backup: backup)
    }

    private static func migrateHistoricalBackupsIfNeeded(beside url: URL) throws {
        let directory = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        guard
            let entries = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil)
        else { return }
        var candidates: [(source: URL, data: Data)] = []
        for entry in entries {
            let name = entry.lastPathComponent
            guard entry != url,
                name.hasSuffix(".\(ext)"),
                name.hasPrefix("\(base).aism-backup-") || name.hasPrefix("\(base).backup-"),
                let attributes = try? FileManager.default.attributesOfItem(atPath: entry.path),
                attributes[.type] as? FileAttributeType == .typeRegular,
                let data = try? Data(contentsOf: entry),
                let text = String(data: data, encoding: .utf8),
                text.contains(marker)
            else { continue }
            candidates.append((entry, data))
        }
        guard !candidates.isEmpty else { return }
        let archive = try prepareBackupDirectory(for: url)
        for item in candidates {
            let destination = archive.appendingPathComponent(item.source.lastPathComponent)
            try OwnerOnlyModes.write(item.data, to: destination)
            try FileManager.default.removeItem(at: item.source)
        }
    }

    /// Reports whether the managed plugin matches the current expected
    /// content for the given relay invocation.
    public static func status(
        at url: URL, relayInvocation: RelayInvocation,
        provider: String = openCode.providerID
    ) -> ProviderConfigurationState {
        guard isSafeManagedPath(url) else { return .blocked }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .missing
        }
        let existing: String
        do {
            existing = try String(contentsOf: url, encoding: .utf8)
        } catch {
            return .blocked
        }
        guard existing.contains(marker) else { return .blocked }
        return existing == pluginContent(relayInvocation: relayInvocation, provider: provider)
            ? .configured
            : .missing
    }

    /// Removes the managed plugin file. A foreign file at the managed path is
    /// refused, never deleted.
    public static func uninstall(
        at url: URL,
        isProduction: Bool = DevelopmentIsolationGuard.currentIsProduction(),
        allowRealProviders: Bool = DevelopmentIsolationGuard.cliAllowsRealProviders,
        realHome: URL? = DevelopmentIsolationGuard.realUserHome()
    ) throws -> Outcome {
        try DevelopmentIsolationGuard.requireWriteAllowed(
            to: url,
            isProduction: isProduction,
            allowRealProviders: allowRealProviders,
            realHome: realHome)
        guard isSafeManagedPath(url) else { return .foreign }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .missing
        }
        let existing: String
        do {
            existing = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw InstallerError.unreadable
        }
        guard existing.contains(marker) else { return .foreign }
        try FileManager.default.removeItem(at: url)
        return .changed(backup: nil)
    }

    private static func write(_ text: String, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try OwnerOnlyModes.write(Data(text.utf8), to: url)
    }
}
