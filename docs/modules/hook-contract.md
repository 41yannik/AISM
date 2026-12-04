# HookContract module

The **privacy boundary** and translation layer between local agent-client hook JSON and the domain event model. It defines the provider-neutral wire format and the allowlist that strips everything sensitive.

**Layer:** Headless core  |  **Links AppKit:** no
**Depends on:** DomainCore  |  **Used by:** RelayKit (sending side), ServerKit (receiving side)
**Source:** `Sources/HookContract/`  |  **Tests:** `Tests/HookContractTests/`

## Why it exists

Agent hook payloads can contain prompts, assistant messages, tool details and transcript paths. None may reach the app, persistence or logs. HookContract enforces this **structurally**: `WireEvent` can hold status metadata and nothing else. The mapper copies named allowlisted fields, never the raw payload.

## Public API

### `WireEvent` (`WireEvent.swift`)

```swift
public struct WireEvent: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var eventID: String
    public var provider: String            // canonical AIProviderCatalog id
    public var providerSessionID: String
    public var hookEventName: String       // normalized lifecycle names (incl. PermissionRequest, PostToolUse*, InputResult)
    public var notificationType: String?   // classification only, never the message text
    public var cwd: String?
    public var workspaceRoot: String?
    public var tty: String?
    public var parentPID: Int32?
    public var processTree: [Int32]
    public var observedAtMicros: Int64
    public var parentStartTimeMicros: Int64?
    public var parentSessionID: String?    // bounded opaque provider identifier
    public var hostWindowToken: String?    // optional; wire schema stays 2
    public var eventSource: EventSource?   // nil decodes as .hook
    public var toolName: String?           // fixed vocabulary for PermissionRequest / PostToolUse*; never tool_input
    public var modelVendor: String?        // vendor implied by Qwen SessionStart.model
    public var modelID: String?            // bounded structured model id
}
```

The one and only payload that travels relay → socket → receiver. Note what is
**absent**: no prompt, no message body, no transcript path, no `tool_input`
(command text, file contents, arguments). The two optional model fields retain
wire schema 2, so an older payload without those keys still decodes.

`parentSessionID` is optional and is accepted only as an opaque identifier:
non-empty, no control characters, no self-link, and no longer than the session
ID bound. It contains no transcript content. Receipt does not by itself prove a
provider integration: the reducer also requires exact ordered evidence, and
the provider must pass a versioned real-client acceptance before aggregation is
described as supported.

### `HookEventMapper` (`HookEventMapper.swift`)

```swift
public enum HookMappingError: Error, Equatable {
    case invalidJSON, missingSessionID
    case unknownHookEvent(String), unsupportedSchemaVersion(Int)
}

public enum HookEventMapper {
    public static let provider = "claude-code"
    public static let wireSchemaVersion = 2
    public static let supportedHookEvents: Set<String>   // thirteen normalized lifecycle events
    public static let unclassified = "unclassified"

    // Relay side: raw hook JSON → redacted WireEvent (allowlist extraction).
    public static func wireEvent(hookJSON data: Data, provider: String,
                                 eventID: String, observedAt: Date,
                                 workspaceRoot: String?, tty: String?,
                                 parentPID: Int32?, processTree: [Int32],
                                 parentStartTimeMicros: Int64?) throws -> WireEvent

    // Receiver side: validated WireEvent → domain SessionEvent.
    public static func sessionEvent(from wire: WireEvent, receivedAt: Date) throws -> SessionEvent
}
```

- **`wireEvent(...)`** canonicalizes the provider, parses the hook JSON and builds the `WireEvent` from named fields only. Gemini `BeforeAgent`/`AfterAgent` and Mistral `post_agent` are normalized. Grok's native camelCase identity/lifecycle fields are converted to the canonical snake_case contract, with contradictory dual aliases rejected. Notifications forward only a classification token, never text. `PermissionRequest`, `PostToolUse` and `PostToolUseFailure` may carry `toolName` only. Only Qwen `SessionStart` may contribute the structured `model` field; all other providers/events drop model-shaped input until a producer contract is verified.
- **`sessionEvent(from:receivedAt:)`** runs in the receiver: it re-validates schema version and event name, then maps to a domain `EventKind`. It independently refuses model fields on non-Qwen/non-`SessionStart` wire events, so a crafted socket payload cannot widen the producer contract. An unclassifiable notification maps to `.metadataOnly` (keeps the session alive but changes no status — correctness over coverage). `PermissionRequest` → permission prompt with pending tool name; `PostToolUse` / `PostToolUseFailure` → `.toolCompleted` (reducer retires a matching pending name); explicit approval resolution hooks → `.permissionResolved`; the content-free `InputResult` → `.inputResolved`, which clears only a question or elicitation and never an unrelated permission.
- **Claude Code notification classification:** without an explicit `notification_type`, the mapper returns `unclassified` rather than guessing `permission` from free-text substrings (live traffic also matched grants, denials and config notices). Other providers keep the legacy text fallback because it is unproven whether they populate `notification_type` at all, and silent loss of yellow is worse than a rare false positive.

## How it fits in

Sits exactly on the relay→socket→store seam. [relay-kit.md](relay-kit.md) calls `wireEvent(...)` and puts the result on the socket; [server-kit.md](server-kit.md) receives the `WireEvent` and calls `sessionEvent(from:)` to produce the `SessionEvent` that [session-store-kit.md](session-store-kit.md) applies via the [domain-core.md](domain-core.md) reducer.

## Invariants & gotchas

- **Allowlist, not blocklist.** New/unknown fields in the hook payload are dropped by default because `wireEvent` only reads named keys.
- **`Stop` maps to `stop(windowFocused: false)`** for now — real focus detection needs the AX work in Plan 3, and `false` is the conservative choice (never falsely "seen").
- **Both sides validate.** The receiver re-checks schema version and event name even though the relay already did — defence in depth against a malformed or hostile socket write.
- **Model identity is metadata, never lifecycle.** Malformed/unknown model IDs
  are discarded without losing the lifecycle event. Model IDs are bounded and
  normalized; prompt, response, notification and tool text are never consulted.
- **Codex hook stdout is a transport concern.** `--codex-hook-response` belongs
  to RelayKit/AISMRelay and prints exactly `{}` plus newline after the bounded
  attempt. It does not widen `WireEvent` or admit the hook response payload.

## Tests

`Tests/HookContractTests/` covers the relay-side redaction (proving prompts, message text and transcript paths never appear in the encoded `WireEvent`, including every supported client), the Qwen-only model allowlist and legacy wire-v2 decoding, the receiver-side mapping of each hook name to its `EventKind`, and the rejection paths (invalid JSON, conflicting Grok aliases, missing session id, unknown event, wrong schema version).
