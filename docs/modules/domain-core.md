# DomainCore module

The pure heart of the system: the session **state model**, the **event model**, the **reducer** that computes new state, and the **UI projections** — all with zero macOS-UI dependencies.

**Layer:** Headless core (pure, Foundation only)  |  **Links AppKit:** no
**Depends on:** Foundation only  |  **Used by:** almost everything (HookContract, Persistence, SessionStoreKit, ServerKit, UIModel, ServerHost, AppCore, AppKitUI)
**Source:** `Sources/DomainCore/`  |  **Tests:** `Tests/DomainCoreTests/`

## Why it exists

Everything that decides *what a session's status is* lives here as pure, deterministic value types and functions. Keeping it free of sockets, files, AppKit and threads means the trickiest logic (the reducer and its invariants) can be unit-tested exhaustively and reasoned about in isolation. Every other module is either a source of events feeding this core or a consumer rendering its output.

## Public API

### The four state dimensions (`Model.swift`)

A session's status is described by **four independent dimensions**, so the tool can express "finished, but you haven't looked" or "was working, but now uncertain" precisely.

```swift
public enum ActivityState: Codable, Sendable, Equatable {
    case working
    case needsInput(InputReason)   // permission | question | elicitation
    case turnFinished
    case idle
    case error
    case unknown
}
public enum InputReason: String, Codable, Sendable, Equatable, CaseIterable { case permission, question, elicitation, sessionLimit, interrupted }
public enum AttentionState: String, Codable, Sendable, Equatable { case seen, unseen }
public enum Confidence: String, Codable, Sendable, Equatable { case exact, heuristic, unknown }
public enum Lifecycle: String, Codable, Sendable, Equatable { case live, stale, closed }
```

- **ActivityState** — what the assistant is doing right now. `turnFinished` means *this reply* is done, not the whole task.
- **AttentionState** — whether *you* have seen the result yet; it is kept for acknowledgement/navigation, not rendered as a separate status.
- **Confidence** — how sure we are (`exact` from a hook, `heuristic` from AX later, `unknown`).
- **Lifecycle** — `live` (current), `stale` (unconfirmed after restart/wake), `closed` (ended).

### `SessionKey`, `Session`, `MonitorState` (`Model.swift`)

```swift
public struct SessionKey: Hashable, Codable, Sendable {
    public let provider: String            // e.g. "claude-code"
    public let providerSessionID: String
    public var storageKey: String { "\(provider)#\(providerSessionID)" }  // stable dictionary key
}

public struct Session: Codable, Equatable, Sendable {
    public var key: SessionKey
    public var cwd: String
    public var tty: String?
    public var parentPID: Int32?
    public var processTree: [Int32]
    public var activity: ActivityState
    public var attention: AttentionState
    public var confidence: Confidence
    public var lifecycle: Lifecycle
    public var activityChangedAt: Date       // when `activity` last changed → drives the duration label
    public var lastObservedAt: Date          // newest hook observation → drives the late-event guard
    public var closedAt: Date?
    public var projectName: String { … }     // last path component of `cwd`
}

public struct MonitorState: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 5
    public static let maxRecentEventIDs = 512
    public var schemaVersion: Int
    public var sessions: [String: SessionRecordV3] // keyed by SessionKey.storageKey
    public var recentEventIDs: RecentEventIndex    // bounded FIFO + lookup index
    public var appliedSequence: UInt64
    public static var empty: MonitorState
}
```

`MonitorState` is the single immutable value that represents "everything the app knows right now". It is `Sendable`, so it can be handed safely between the store actor and the UI.

### The event model (`Events.swift`)

```swift
public enum EventSource: String, Codable, Sendable, Equatable { case hook, ax, ui, system }
public enum NotificationKind: String, Codable, Sendable, Equatable {
    case permissionPrompt = "permission_prompt"
    case agentNeedsInput  = "agent_needs_input"
    case elicitationDialog = "elicitation_dialog"
    case idlePrompt       = "idle_prompt"
    case agentCompleted   = "agent_completed"
}
public struct SessionObservation: Codable, Equatable, Sendable {
    … key, cwd?, tty?, parentPID?, processTree
    public var modelIdentity: ModelIdentity? // bounded structured metadata only
}
public enum EventKind: Codable, Equatable, Sendable {
    case sessionStart, userPromptSubmit
    case notification(NotificationKind)
    case stop(windowFocused: Bool)
    case stopFailure
    case turnInterrupted
    case permissionResolved          // dedicated resolution hook (e.g. Kimi)
    case toolCompleted               // PostToolUse*; retires matching pending tool names
    case sessionEnd, metadataOnly, markSeen
    case markStale(reason: String)
    case livenessConfirmed, processMissing, wake, endedByReconciliation
    // plus localStore kinds for file-backed sources
}
public struct SessionEvent: Codable, Equatable, Sendable {
    public var eventID: String        // idempotency key
    public var schemaVersion: Int
    public var source: EventSource
    public var observedAt: Date       // when it happened at the source
    public var receivedAt: Date       // when the app received it
    public var observation: SessionObservation
    public var kind: EventKind
    public var toolName: String?      // fixed vocabulary for permission / toolCompleted only
}
```

A `SessionEvent` is the *only* thing that changes state. `EventSource` marks who observed it — this is how the reducer knows a fresh `hook` observation outranks an `ax`/`ui`/`system` one. While activity is `needsInput(.permission)`, provider evidence may hold `pendingToolNames: Set<String>`; `.toolCompleted` removes a matching name and clears permission only when the set is empty (see [state-model](../architecture/state-model.md)).

`ModelIdentity` is deliberately independent of `SessionKey.provider`: the
first says which model answered, the second which local client owns the
lifecycle. The reducer persists only fresh exact candidates as
`ModelIdentityEvidence` (sensor, confidence, time and ingest sequence). Older
or weaker candidates are ignored; two different eligible exact claims clear
the presentation value and leave a sticky conflict. The production wire path
currently supplies this field only from Qwen `SessionStart.model`.

### The reducer (`Reducer.swift`)

```swift
public enum Reducer {
    public static func reduce(_ state: MonitorState, _ event: SessionEvent) -> MonitorState
    public static func purgingClosed(_ state: MonitorState, before cutoff: Date) -> MonitorState
    public static func markingAllLiveStale(_ state: MonitorState) -> MonitorState
}
```

- **`reduce`** — the pure state transition: `(oldState, event) → newState`. No I/O, no side effects, deterministic.
- **`purgingClosed`** — drops `closed` sessions older than a cutoff (the 24 h retention). Live/stale sessions are never purged by age.
- **`markingAllLiveStale`** — the recovery rule: turns every `live` session into `stale`. Called at startup so nothing loaded from disk poses as confirmed-live.

### The UI projections (`Projections.swift`)

```swift
public enum StatusSymbol { public static func symbol(for session: Session) -> String }   // 🔴/🔴?/🟡/🟢/⚪?/⚠️
public enum SessionSort {
    public static func rank(_ session: Session) -> Int
    public static func visibleSorted(_ state: MonitorState) -> [Session]                  // hides closed, urgency order (CLI, diagnostics); the panel rail uses UIModel's PanelOrdering instead, on purpose
}
```

Pure functions that turn a `Session`/`MonitorState` into the symbol and ordering the UI shows. They are the stable boundary the whole UI layer builds on — see [ui-model.md](ui-model.md).

## How it fits in

DomainCore has no dependencies (bar Foundation) and imports nothing project-specific. Events flow *in* as `SessionEvent`s (built by [hook-contract.md](hook-contract.md) from the socket, or by [app-core.md](app-core.md) for `markSeen`); state flows *out* as `MonitorState`, persisted by [persistence.md](persistence.md), serialized by [session-store-kit.md](session-store-kit.md), and rendered by [ui-model.md](ui-model.md).

## Invariants & gotchas

- **Stale/uncertain is never confident.** `StatusSymbol` returns `⚪?` for any `stale` session regardless of its activity — a stale "working" is never shown as 🔴. This is the project's central promise.
- **Idempotency.** `reduce` ignores an event whose `eventID` is already in `recentEventIDs` (a bounded 512-entry FIFO), so duplicate/re-delivered events are safe.
- **Late-event guard.** A hook event older than the session's `lastObservedAt` may refresh metadata but never rewinds `activity`/`attention`. Only `hook`-source events advance the ordering clock (`lastObservedAt`).
- **Model identity is fail-closed.** It is never inferred from provider name or content. Missing/conflicting evidence projects as nil, and delayed or weaker evidence cannot replace a fresh exact value.
- **`needsInput` persists** until a positive follow-up (a prompt, stop, etc.); an `idle_prompt` notification does *not* clear it.
- **`turnFinished` ≠ task done.** It only means the current reply ended.

## Tests

`Tests/DomainCoreTests/` covers every reducer transition, idempotency, the FIFO cap, the late-event guard, ordered model identity and conflicts, `needsInput` persistence, lifecycle (`stop`/`sessionEnd`/`markStale`/`markSeen`), purge/retention, and the symbol/sort projections including the stale-safety cases.
