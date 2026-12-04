import Foundation
import DomainCore

public enum HookMappingError: Error, Equatable {
    case invalidJSON
    case missingSessionID
    case unknownHookEvent(String)
    case unsupportedSchemaVersion(Int)
    case invalidPayload(String)
}

public enum HookEventMapper {

    public static let provider = "claude-code"
    public static let wireSchemaVersion = 2
    public static let maxEventIDBytes = 256
    public static let maxSessionIDBytes = 512
    public static let maxCWDBytes = 4_096
    public static let maxTTYBytes = 1_024
    public static let maxNotificationTypeBytes = 128
    /// Tool names are a small fixed vocabulary (`Bash`, `Write`, an MCP tool
    /// id, ...), never the tool's arguments. Same length ceiling as
    /// `notificationType`, another classification-only field.
    public static let maxToolNameBytes = 128
    public static let maxFutureSkew: TimeInterval = 300

    /// An identity that reaches a storage key, a state file and the panel must
    /// be free of control characters. A NUL in a session id survives JSON
    /// encoding and then travels into every comparison and every label.
    public static func containsControlCharacter(_ value: String) -> Bool {
        value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// Rejects path-traversal tokens in session and parent session identifiers
    /// before any downstream reader builds a file path from them.
    public static func containsUnsafePathComponent(_ value: String) -> Bool {
        value == "." || value == ".." || value.contains("..")
            || value.contains("/") || value.contains("\\")
    }

    /// Paths are laxer: a newline in a directory name is legal on macOS, a NUL
    /// never is, and it would truncate the path in any C API that sees it.
    static func containsNullByte(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0.value == 0 }
    }
    public static let supportedHookEvents: Set<String> = [
        "SessionStart", "UserPromptSubmit", "Notification", "PermissionRequest",
        "PermissionResult", "InputResult", "Stop", "StopFailure",
        "Interrupt", "CwdChanged", "SessionEnd", "StatusUnknown",
        "PostToolUse", "PostToolUseFailure",
    ]
    /// Hook names whose payload carries a `tool_name` field worth forwarding.
    /// `tool_input` (the command, file contents, ...) never crosses this
    /// boundary regardless of hook name.
    private static let toolNameBearingHookEvents: Set<String> = [
        "PermissionRequest", "PostToolUse", "PostToolUseFailure",
    ]
    /// The closed set of raw event names a relay `--hook-event` flag may carry.
    /// Some clients (Antigravity) fire hooks whose payload has no event-name
    /// field, so the installed hook command states the name instead. The set is
    /// raw names, before normalization: `PreInvocation` and `PreToolUse` are
    /// not themselves supported lifecycle names. An unknown value is ignored,
    /// never guessed.
    static let declaredHookEvents: Set<String> = [
        "SessionStart", "PreInvocation", "PreToolUse", "PostToolUse", "Stop",
    ]
    /// Sentinel for notifications we could not classify. The receiver maps it
    /// to metadataOnly so an uncertain observation never fakes a status.
    public static let unclassified = "unclassified"

    // MARK: Relay side (allowlist redaction)

    public static func wireEvent(
        hookJSON data: Data,
        provider requestedProvider: String = provider,
        eventID: String,
        observedAt: Date,
        workspaceRoot: String? = nil,
        tty: String?,
        parentPID: Int32?,
        processTree: [Int32],
        parentStartTimeMicros: Int64? = nil,
        hostProgram: String? = nil,
        hostWindowToken: String? = nil,
        declaredHookEvent: String? = nil
    ) throws -> WireEvent {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HookMappingError.invalidJSON
        }
        guard let canonicalProvider = AIProviderCatalog.canonicalID(requestedProvider) else {
            throw HookMappingError.invalidPayload("unsupported provider")
        }
        let rawName = try resolvedRawHookName(
            object, provider: canonicalProvider, declaredHookEvent: declaredHookEvent)
        let name = try resolvedHookEvent(rawName, provider: canonicalProvider, object: object)
        guard supportedHookEvents.contains(name) else {
            throw HookMappingError.unknownHookEvent(rawName)
        }
        let sessionID = try resolvedSessionID(object, provider: canonicalProvider)
        guard !containsUnsafePathComponent(sessionID) else {
            throw HookMappingError.invalidPayload("session id contains unsafe path component")
        }
        if canonicalProvider == provider, hasForeignClaudePayloadMarkers(object) {
            throw HookMappingError.invalidPayload("foreign provider payload")
        }
        let payloadWorkspaceRoot = try resolvedWorkspaceRoot(object, provider: canonicalProvider)
        let parentSnake = object["parent_session_id"] as? String
        let parentCamel = object["parentSessionId"] as? String
        if let parentSnake, let parentCamel, parentSnake != parentCamel {
            throw HookMappingError.invalidPayload("conflicting parent session aliases")
        }
        let parentSessionID = parentSnake ?? parentCamel
        if let parentSessionID, containsUnsafePathComponent(parentSessionID) {
            throw HookMappingError.invalidPayload("parent session id contains unsafe path component")
        }
        let structuredModel = structuredModelFields(
            object, provider: canonicalProvider, hookEventName: name)
        let effectiveWorkspaceRoot: String? =
            canonicalProvider == "antigravity" && isNativeAntigravityPayload(object)
            ? (object["workspacePaths"] != nil
                ? payloadWorkspaceRoot : (payloadWorkspaceRoot ?? workspaceRoot))
            : (workspaceRoot ?? payloadWorkspaceRoot)
        // Allowlist extraction only: everything else in the payload (prompt,
        // message text, transcript path, unknown fields) is dropped here and
        // never leaves the relay process.
        return WireEvent(
            schemaVersion: wireSchemaVersion,
            eventID: eventID,
            provider: canonicalProvider,
            providerSessionID: sessionID,
            hookEventName: name,
            notificationType: name == "Notification"
                ? try resolvedNotificationType(
                    object, provider: canonicalProvider, rawName: rawName) : nil,
            cwd: object["cwd"] as? String,
            workspaceRoot: effectiveWorkspaceRoot,
            tty: tty,
            parentPID: parentPID,
            processTree: processTree,
            observedAtMicros: Int64((observedAt.timeIntervalSince1970 * 1_000_000).rounded()),
            parentStartTimeMicros: parentStartTimeMicros,
            parentSessionID: parentSessionID,
            eventSource: .hook,
            hostProgram: hostProgram,
            hostWindowToken: hostWindowToken,
            toolName: resolvedToolName(
                object, provider: canonicalProvider, hookEventName: name),
            modelVendor: structuredModel.vendor,
            modelID: structuredModel.model
        )
    }

    /// Detects Cursor or Grok fields arriving on an unflagged Claude Code hook
    /// payload so foreign clients sharing `~/.claude/settings.json` never
    /// create duplicate `claude-code` rows.
    private static func hasForeignClaudePayloadMarkers(_ object: [String: Any]) -> Bool {
        object["conversation_id"] != nil
            || object["generation_id"] != nil
            || object["cursor_version"] != nil
            || object["workspace_roots"] != nil
            || object["hookEventName"] != nil
            || object["workspaceRoot"] != nil
            || object["sessionId"] != nil
    }

    /// Hook events that may carry the documented structured model field, per
    /// provider. Nothing else is inspected, so a mid-turn payload never
    /// introduces a model label, and no message or prompt field is read.
    private static let modelBearingHookEvents: [String: Set<String>] = [
        "qwen-code": ["SessionStart"],
        "opencode": ["SessionStart", "UserPromptSubmit", "Stop"],
        "mimo-code": ["SessionStart", "UserPromptSubmit", "Stop"],
        "muse-code": ["SessionStart", "UserPromptSubmit", "Stop"],
        "claude-code": ["SessionStart", "UserPromptSubmit", "Stop"],
        "codex": ["SessionStart", "UserPromptSubmit", "Stop"],
        "cursor": ["SessionStart", "UserPromptSubmit", "Stop"],
        "antigravity": ["SessionStart", "UserPromptSubmit", "Stop"],
    ]

    /// Reads the bounded structured model field and nothing else. Values that
    /// do not normalize are dropped here, at the relay boundary: a model label
    /// is metadata, so a malformed one must never cost the lifecycle event.
    private static func structuredModelFields(
        _ object: [String: Any], provider: String, hookEventName: String
    ) -> (vendor: String?, model: String?) {
        guard let bearing = modelBearingHookEvents[provider],
            bearing.contains(hookEventName)
        else { return (nil, nil) }
        let model: String?
        if provider == "antigravity" {
            let raw = object["modelName"] as? String
            if raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "auto" {
                return (nil, nil)
            }
            model = raw
        } else {
            model = object["model"] as? String
        }
        guard
            case .identity(let identity) = ModelIdentityNormalizer.normalize(
                vendor: nil, model: model)
        else { return (nil, nil) }
        return (identity.vendorID, identity.modelID)
    }

    /// Receiver-side normalization of the wire model fields. Exposed so the
    /// privacy and rejection rules are testable without a socket.
    public static func modelIdentity(from wire: WireEvent) -> ModelIdentityDecision {
        guard let bearing = modelBearingHookEvents[wire.provider],
            bearing.contains(wire.hookEventName)
        else { return .absent }
        return ModelIdentityNormalizer.normalize(vendor: wire.modelVendor, model: wire.modelID)
    }

    /// An Antigravity `ask_question` or blocking `notify_user` arrives as a
    /// native `PreToolUse` and is classified structurally, never by message
    /// text. Every other notification goes through `classifyNotification`.
    private static func resolvedNotificationType(
        _ object: [String: Any], provider: String, rawName: String
    ) throws -> String {
        if provider == "antigravity", rawName == "PreToolUse",
            isNativeAntigravityPayload(object),
            let tool = antigravityAskToolName(object),
            tool == "ask_question" || tool == "notify_user"
        {
            return NotificationKind.agentNeedsInput.rawValue
        }
        return try classifyNotification(object, provider: provider)
    }

    /// Prefers an explicit notification_type field. Without one, claude-code
    /// is reported `unclassified` rather than guessed: Claude Code's current
    /// hooks contract documents `notification_type` as effectively required
    /// on every Notification payload (only `title` is optional), so a missing
    /// field there is malformed or legacy input, not a message the guess was
    /// ever needed for, and guessing "permission" from a bare text search
    /// (verified live: it also matches config notices, resolved grants and
    /// denials, unrelated file paths) is exactly what AGENTS.md rule 1
    /// forbids ("im Zweifel unknown ausgeben, nicht raten").
    ///
    /// Every OTHER provider keeps the text-derived guess: this codebase has
    /// no evidence their Notification hooks populate notification_type at
    /// all, so removing the guess there would trade a rare false "needs
    /// input" for a routine, silent false "all clear" — worse, and exactly
    /// the class of failure already known from other AISM signal gaps.
    static func classifyNotification(
        _ object: [String: Any], provider: String
    ) throws -> String {
        if let explicit = try inputString(
            object, snakeKey: "notification_type", camelKey: "notificationType",
            provider: provider
        ), !explicit.isEmpty {
            if provider == "gemini-cli", explicit == "ToolPermission" {
                return NotificationKind.permissionPrompt.rawValue
            }
            return explicit
        }
        guard provider != "claude-code" else { return unclassified }
        let message = (object["message"] as? String ?? "").lowercased()
        if message.contains("permission") {
            return NotificationKind.permissionPrompt.rawValue
        }
        if message.contains("waiting for your input") {
            return NotificationKind.idlePrompt.rawValue
        }
        return unclassified
    }

    /// Reads an event-name key strictly. A key that is present but not a string
    /// (a number, a boolean, null) is malformed input, never treated as absent:
    /// otherwise the relay `--hook-event` flag would manufacture a lifecycle
    /// event out of a malformed payload.
    private static func payloadEventName(
        _ object: [String: Any], key: String
    ) throws -> String? {
        guard let raw = object[key] else { return nil }
        guard let name = raw as? String else {
            throw HookMappingError.invalidPayload("malformed \(key)")
        }
        return name
    }

    /// The event name a payload states itself. The snake_case key is every
    /// provider's field; the camelCase alias applies to Grok and Antigravity
    /// native contracts. A payload that names the event twice with two
    /// different values is contradictory and refused.
    private static func payloadHookEventName(
        _ object: [String: Any], provider: String
    ) throws -> String? {
        let snake = try payloadEventName(object, key: "hook_event_name")
        let camel =
            (provider == "grok" || provider == "antigravity")
            ? try payloadEventName(object, key: "hookEventName") : nil
        if let snake, let camel, snake != camel {
            throw HookMappingError.invalidPayload("conflicting hook_event_name aliases")
        }
        return snake ?? camel
    }

    /// Resolves the raw event name from the payload and an optional relay
    /// `--hook-event` flag. The flag exists for exactly one case: Antigravity
    /// fires native hooks whose payload carries no event name, so the installed
    /// command states it. Honoring the flag for any other provider, or for a
    /// non-native payload, would let the flag manufacture a lifecycle event
    /// without the payload evidence the native gates require, so it is ignored
    /// there. An unknown flag value is ignored, never guessed. When both the
    /// payload and the flag name an event and they disagree, the input is
    /// contradictory and refused rather than silently picked.
    static func resolvedRawHookName(
        _ object: [String: Any], provider: String, declaredHookEvent: String?
    ) throws -> String {
        let payloadName = try payloadHookEventName(object, provider: provider)
        let honorsFlag = provider == "antigravity" && isNativeAntigravityPayload(object)
        guard honorsFlag, let declared = declaredHookEvent,
            declaredHookEvents.contains(declared)
        else {
            guard let payloadName else { throw HookMappingError.invalidJSON }
            return payloadName
        }
        if let payloadName, payloadName != declared {
            throw HookMappingError.invalidPayload("declared hook event conflicts with the payload")
        }
        return payloadName ?? declared
    }

    /// Grok's native hook contract uses camelCase while the Claude-compatible
    /// contracts use snake_case. Accept aliases only for Grok and reject a
    /// contradictory dual representation instead of guessing which identity
    /// or lifecycle value is authoritative.
    private static func inputString(
        _ object: [String: Any], snakeKey: String, camelKey: String, provider: String
    ) throws -> String? {
        let snakeValue = object[snakeKey] as? String
        let camelValue = provider == "grok" ? object[camelKey] as? String : nil
        if let snakeValue, let camelValue, snakeValue != camelValue {
            throw HookMappingError.invalidPayload("conflicting \(snakeKey) aliases")
        }
        return snakeValue ?? camelValue
    }

    /// Cursor's `stop` event name is not itself a supported lifecycle name.
    /// The status field chooses Stop, StopFailure, or Interrupt. Any other
    /// status is dropped. The error text is never read.
    private static func resolvedHookEvent(
        _ rawName: String, provider: String, object: [String: Any]
    ) throws -> String {
        if provider == "cursor", rawName == "stop" {
            switch object["status"] as? String {
            case "completed": return "Stop"
            case "error": return "StopFailure"
            case "aborted": return "Interrupt"
            default: throw HookMappingError.unknownHookEvent(rawName)
            }
        }
        if provider == "antigravity", isNativeAntigravityPayload(object) {
            // `ask_permission` waits for an approval; `ask_question` and a
            // blocking `notify_user` wait for an answer. They open and close
            // distinct waits so a question never shows as an approval.
            switch rawName {
            case "PreToolUse":
                switch antigravityAskToolName(object) {
                case "ask_permission": return "PermissionRequest"
                case "ask_question", "notify_user": return "Notification"
                default: throw HookMappingError.unknownHookEvent(rawName)
                }
            case "PostToolUse":
                switch antigravityAskToolName(object) {
                case "ask_permission": return "PostToolUse"
                case "ask_question", "notify_user": return "InputResult"
                default: throw HookMappingError.unknownHookEvent(rawName)
                }
            case "Stop":
                // Native stops require a boolean `fullyIdle` and a known
                // ExecutorTerminationReason. When a foreground turn finishes
                // while background work keeps `fullyIdle` false, map to
                // `StatusUnknown` so stale working status clears safely.
                guard let idle = jsonBoolean(object["fullyIdle"]) else {
                    throw HookMappingError.unknownHookEvent(rawName)
                }
                switch object["terminationReason"] as? String {
                case "NO_TOOL_CALL", "TERMINAL_STEP_TYPE", "INJECTED_RESPONSE", "model_stop":
                    return idle ? "Stop" : "StatusUnknown"
                case "ERROR", "error":
                    // Background work that keeps running (`fullyIdle` false)
                    // makes a failed row a guess, so it stays unknown.
                    return idle ? "StopFailure" : "StatusUnknown"
                case "USER_CANCELED":
                    return "Interrupt"
                case "TERMINAL_CUSTOM_HOOK", "MAX_INVOCATIONS", "MAX_FORCED_INVOCATIONS",
                    "MAX_TOKEN_BUDGET_EXCEEDED":
                    // A custom hook ended the turn, not the user: no claim.
                    return "StatusUnknown"
                default:
                    throw HookMappingError.unknownHookEvent(rawName)
                }
            default:
                break
            }
        }
        guard let name = normalizedHookEvent(rawName, provider: provider) else {
            throw HookMappingError.unknownHookEvent(rawName)
        }
        return name
    }

    /// Antigravity's native payloads carry `conversationId`. The emit-shaped
    /// `aism emit` payload carries `session_id` instead and must not go through
    /// the native gates (it has no `fullyIdle`).
    private static func isNativeAntigravityPayload(_ object: [String: Any]) -> Bool {
        object["conversationId"] != nil
    }

    /// A JSON boolean, never a number. Foundation bridges numbers through
    /// `NSNumber`, so `as? Bool` would accept `1` as true and let malformed
    /// idle evidence through the native stop gate.
    private static func jsonBoolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber,
            CFGetTypeID(number) == CFBooleanGetTypeID()
        else { return nil }
        return number.boolValue
    }

    /// Antigravity names its interactive tools in `toolCall.name`. Only
    /// `ask_question`, `ask_permission`, and `notify_user` with boolean
    /// `args.BlockedOnUser == true` are meaningful to AISM; text fields are
    /// never read.
    private static func antigravityAskToolName(_ object: [String: Any]) -> String? {
        guard let call = object["toolCall"] as? [String: Any],
            let name = call["name"] as? String
        else { return nil }
        switch name {
        case "ask_question", "ask_permission":
            return name
        case "notify_user":
            guard let args = call["args"] as? [String: Any],
                jsonBoolean(args["BlockedOnUser"]) == true
            else { return nil }
            return name
        default:
            return nil
        }
    }

    /// The `toolName` that may reach the wire. Antigravity reads `toolCall.name`
    /// limited to the ask tools; every other provider keeps the documented
    /// `tool_name` field, and only on the hook names that carry it.
    private static func resolvedToolName(
        _ object: [String: Any], provider: String, hookEventName: String
    ) -> String? {
        if provider == "antigravity" {
            return antigravityAskToolName(object)
        }
        return toolNameBearingHookEvents.contains(hookEventName)
            ? object["tool_name"] as? String : nil
    }

    /// Cursor identifies a session by `session_id` or `conversation_id`.
    /// Two different values are invalid. Every other provider keeps the
    /// existing `session_id` field.
    private static func resolvedSessionID(
        _ object: [String: Any], provider: String
    ) throws -> String {
        if provider == "cursor" {
            let session = object["session_id"] as? String
            let conversation = object["conversation_id"] as? String
            if let session, let conversation, session != conversation {
                throw HookMappingError.invalidPayload("conflicting session ids")
            }
            guard let sessionID = session ?? conversation, !sessionID.isEmpty else {
                throw HookMappingError.missingSessionID
            }
            return sessionID
        }
        if provider == "antigravity", object["conversationId"] != nil {
            // A present `conversationId` must be a non-empty string. A null or
            // numeric one is malformed input, never a fallback to `session_id`.
            guard let conversation = object["conversationId"] as? String,
                !conversation.isEmpty
            else {
                throw HookMappingError.invalidPayload("malformed conversationId")
            }
            // A native payload that also states a disagreeing `session_id` is
            // contradictory, not a guess between two ids.
            if let session = object["session_id"] as? String, session != conversation {
                throw HookMappingError.invalidPayload("conflicting session ids")
            }
            return conversation
        }
        guard
            let sessionID = try inputString(
                object, snakeKey: "session_id", camelKey: "sessionId", provider: provider
            ), !sessionID.isEmpty
        else {
            throw HookMappingError.missingSessionID
        }
        return sessionID
    }

    /// Cursor takes a string `cwd` when present, otherwise the single
    /// `workspace_roots` element. Two or more roots leave the workspace empty.
    /// Other providers keep `workspace_root`.
    private static func resolvedWorkspaceRoot(
        _ object: [String: Any], provider: String
    ) throws -> String? {
        if provider == "cursor" {
            if let cwd = object["cwd"] as? String, !cwd.isEmpty {
                return cwd
            }
            if let roots = object["workspace_roots"] as? [String], roots.count == 1 {
                return roots[0]
            }
            return nil
        }
        if provider == "antigravity", isNativeAntigravityPayload(object) {
            // Antigravity lists its workspace roots in `workspacePaths`. Only a
            // single unambiguous root becomes the workspace; any other count
            // leaves it empty rather than picking one.
            guard let paths = object["workspacePaths"] as? [String], paths.count == 1 else {
                return nil
            }
            return paths[0]
        }
        return try inputString(
            object, snakeKey: "workspace_root", camelKey: "workspaceRoot", provider: provider)
    }

    // MARK: Receiver side

    private static func absolutePath(_ path: String) -> String? {
        path.hasPrefix("/") ? path : nil
    }

    public static func sessionEvent(from wire: WireEvent, receivedAt: Date) throws -> SessionEvent {
        guard wire.schemaVersion == wireSchemaVersion else {
            throw HookMappingError.unsupportedSchemaVersion(wire.schemaVersion)
        }
        guard AIProviderCatalog.canonicalID(wire.provider) == wire.provider else {
            throw HookMappingError.invalidPayload("unsupported provider")
        }
        guard !wire.eventID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw HookMappingError.invalidPayload("event id is empty")
        }
        guard wire.eventID.utf8.count <= maxEventIDBytes else {
            throw HookMappingError.invalidPayload("event id too long")
        }
        guard !containsControlCharacter(wire.eventID) else {
            throw HookMappingError.invalidPayload("event id contains control characters")
        }
        guard !wire.providerSessionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw HookMappingError.invalidPayload("session id is empty")
        }
        guard wire.providerSessionID.utf8.count <= maxSessionIDBytes else {
            throw HookMappingError.invalidPayload("session id too long")
        }
        guard !containsControlCharacter(wire.providerSessionID) else {
            throw HookMappingError.invalidPayload("session id contains control characters")
        }
        guard !containsUnsafePathComponent(wire.providerSessionID) else {
            throw HookMappingError.invalidPayload("session id contains unsafe path component")
        }
        guard supportedHookEvents.contains(wire.hookEventName) else {
            throw HookMappingError.unknownHookEvent(wire.hookEventName)
        }
        if wire.hookEventName == "StatusUnknown", !allowsStatusUnknown(provider: wire.provider) {
            throw HookMappingError.unknownHookEvent(wire.hookEventName)
        }
        let source = wire.eventSource ?? .hook
        guard source == .hook || source == .runtimeAPI else {
            throw HookMappingError.invalidPayload("unsupported event source")
        }
        if let cwd = wire.cwd {
            guard cwd.utf8.count <= maxCWDBytes else {
                throw HookMappingError.invalidPayload("cwd too long")
            }
            guard !containsNullByte(cwd) else {
                throw HookMappingError.invalidPayload("cwd contains a null byte")
            }
        }
        if let workspaceRoot = wire.workspaceRoot {
            guard workspaceRoot.utf8.count <= maxCWDBytes else {
                throw HookMappingError.invalidPayload("workspace root too long")
            }
            guard !containsNullByte(workspaceRoot) else {
                throw HookMappingError.invalidPayload("workspace root contains a null byte")
            }
        }
        if let tty = wire.tty {
            guard tty.utf8.count <= maxTTYBytes else {
                throw HookMappingError.invalidPayload("tty too long")
            }
            guard !containsControlCharacter(tty) else {
                throw HookMappingError.invalidPayload("tty contains control characters")
            }
        }
        if let hostProgram = wire.hostProgram {
            // A classification, so the check is membership, not length: an
            // unknown token is refused rather than stored.
            guard HostLocatorContract.isKnownProgram(hostProgram) else {
                throw HookMappingError.invalidPayload("unknown host program")
            }
        }
        if let hostWindowToken = wire.hostWindowToken {
            guard hostWindowToken.utf8.count <= HostLocatorContract.maximumComponentBytes else {
                throw HookMappingError.invalidPayload("host window token too long")
            }
            guard !containsControlCharacter(hostWindowToken) else {
                throw HookMappingError.invalidPayload(
                    "host window token contains control characters")
            }
            // The shape is what guarantees no path and no socket got through.
            guard HostLocatorContract.isWellFormedWindowToken(hostWindowToken) else {
                throw HookMappingError.invalidPayload("malformed host window token")
            }
        }
        if let notificationType = wire.notificationType {
            guard notificationType.utf8.count <= maxNotificationTypeBytes else {
                throw HookMappingError.invalidPayload("notification type too long")
            }
            guard !containsControlCharacter(notificationType) else {
                throw HookMappingError.invalidPayload("notification type contains control characters")
            }
        }
        if let toolName = wire.toolName {
            guard toolName.utf8.count <= maxToolNameBytes else {
                throw HookMappingError.invalidPayload("tool name too long")
            }
            guard !containsControlCharacter(toolName) else {
                throw HookMappingError.invalidPayload("tool name contains control characters")
            }
        }
        if let parentSessionID = wire.parentSessionID {
            guard !parentSessionID.isEmpty,
                parentSessionID.utf8.count <= maxSessionIDBytes,
                !containsControlCharacter(parentSessionID),
                !containsUnsafePathComponent(parentSessionID),
                parentSessionID != wire.providerSessionID
            else {
                throw HookMappingError.invalidPayload("invalid parent session id")
            }
        }
        if let parentPID = wire.parentPID, parentPID <= 0 {
            throw HookMappingError.invalidPayload("parent pid must be positive")
        }
        if wire.processTree.contains(where: { $0 <= 0 }) {
            throw HookMappingError.invalidPayload("process tree pid must be positive")
        }
        if let startTime = wire.parentStartTimeMicros {
            guard startTime > 0 else {
                throw HookMappingError.invalidPayload("parent start time must be positive")
            }
            guard wire.parentPID != nil else {
                throw HookMappingError.invalidPayload("parent start time requires parent pid")
            }
        }
        guard wire.observedAtMicros > 0 else {
            throw HookMappingError.invalidPayload("observed time must be positive")
        }
        let reportedAt = Date(timeIntervalSince1970: Double(wire.observedAtMicros) / 1_000_000)
        guard reportedAt <= receivedAt.addingTimeInterval(maxFutureSkew) else {
            throw HookMappingError.invalidPayload("observed time too far in future")
        }
        // Anything still ahead of the moment we received it is clock skew, not
        // information: hook and app share one machine clock, so a future stamp
        // can only come from an NTP step or a rewritten payload. Left as-is it
        // would enter the ledger and stay "fresh" for its whole TTL while every
        // honest witness aged past it, which is the shape of a confidently
        // wrong row. Same reasoning as the OTLP parser's clamp.
        let observedAt = min(reportedAt, receivedAt)
        let cappedProcessTree = Array(wire.processTree.prefix(64))
        let kind: EventKind
        switch wire.hookEventName {
        case "SessionStart":
            kind = .sessionStart
        case "UserPromptSubmit":
            kind = .userPromptSubmit
        case "Stop":
            // Focus detection arrives with the AX plan; until then a finished
            // turn conservatively counts as unseen.
            kind = .stop(windowFocused: false)
        case "StatusUnknown":
            kind = .providerStatusUnknown
        case "StopFailure":
            kind = .stopFailure
        case "Interrupt":
            kind = .turnInterrupted
        case "PermissionResult":
            kind = .permissionResolved
        case "InputResult":
            kind = .inputResolved
        case "SessionEnd":
            kind = .sessionEnd
        case "PermissionRequest":
            kind = .notification(.permissionPrompt)
        case "PostToolUse", "PostToolUseFailure":
            kind = .toolCompleted
        case "CwdChanged":
            kind = .metadataOnly
        default:  // "Notification", guarded by supportedHookEvents above
            if let type = wire.notificationType, let known = NotificationKind(rawValue: type) {
                kind = .notification(known)
            } else {
                kind = .metadataOnly
            }
        }
        let observation = SessionObservation(
            key: SessionKey(provider: wire.provider, providerSessionID: wire.providerSessionID),
            // A path that is not absolute could reach an editor launcher as
            // one of its options. Only the path is dropped, so the reducer
            // keeps the session's last good one.
            cwd: wire.cwd.flatMap(absolutePath),
            workspaceRoot: wire.workspaceRoot.flatMap(absolutePath),
            tty: wire.tty,
            parentPID: wire.parentPID,
            processTree: cappedProcessTree,
            processStartTimeMicros: wire.parentStartTimeMicros.flatMap { $0 > 0 ? $0 : nil },
            parentSessionID: wire.parentSessionID,
            hostProgram: wire.hostProgram,
            hostWindowToken: wire.hostWindowToken,
            modelIdentity: modelIdentity(from: wire).identity
        )
        return SessionEvent(
            eventID: wire.eventID,
            schemaVersion: wire.schemaVersion,
            source: source,
            sensorID: SensorID(
                kind: source.sensorKind,
                instance: source == .runtimeAPI ? "controlled-runtime" : "default"),
            providerVersion: nil,
            observedAt: observedAt,
            receivedAt: receivedAt,
            observation: observation,
            kind: kind,
            toolName: wire.toolName
        )
    }

    private static func allowsStatusUnknown(provider: String) -> Bool {
        AIProviderCatalog.isOpenCodeFamily(provider) || provider == "antigravity"
    }

    /// Normalizes the lifecycle vocabulary of supported local agent clients
    /// into the small privacy-preserving state machine consumed by DomainCore.
    public static func normalizedHookEvent(_ rawName: String, provider: String) -> String? {
        guard let canonical = AIProviderCatalog.canonicalID(provider) else { return nil }
        if rawName == "StatusUnknown" {
            return allowsStatusUnknown(provider: canonical) ? rawName : nil
        }
        if supportedHookEvents.contains(rawName) { return rawName }
        switch canonical {
        case "gemini-cli":
            switch rawName {
            case "BeforeAgent": return "UserPromptSubmit"
            case "AfterAgent": return "Stop"
            default: return nil
            }
        case "mistral-vibe":
            return rawName == "post_agent" ? "Stop" : nil
        case "antigravity":
            // Antigravity fires a pre-invocation hook whose payload carries no
            // event name; the installed command declares it with `--hook-event`.
            return rawName == "PreInvocation" ? "UserPromptSubmit" : nil
        case "cursor":
            switch rawName {
            case "sessionStart": return "SessionStart"
            case "beforeSubmitPrompt": return "UserPromptSubmit"
            case "sessionEnd": return "SessionEnd"
            default: return nil
            }
        default:
            return nil
        }
    }
}
