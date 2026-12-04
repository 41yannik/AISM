# Glossary

Key terms used throughout the code and docs, in one place.

### Session
One AI coding conversation (e.g. a Claude Code session), identified by a **provider** + **provider session id**. Its combined key's string form (`provider#id`) is the `storageKey` used everywhere as a dictionary key.

### Provider
The assistant/app a session belongs to — currently `"claude-code"`. Later plans add more (Cursor, Codex, …).

### Hook
A Claude Code **global hook**: a command Claude Code runs when a session event happens (start, prompt submitted, notification, stop, end). Here, that command is `aism relay`. Installed into `~/.claude/settings.json`.

### Relay
The short-lived `aism relay` mode a hook runs. It redacts the hook payload to the allowlisted wire format, enriches it with process info, sends it over the socket, and exits 0 fast. See [RelayKit](../modules/relay-kit.md).

### WireEvent
The tiny, redacted payload that crosses the socket — the **privacy boundary**. It holds status metadata only (session id, hook name, notification classification, cwd, pid/tty, timestamps) and *cannot* hold prompt/answer text. See [HookContract](../modules/hook-contract.md).

### SessionEvent
The internal event the reducer consumes, produced from a `WireEvent` on the receiving side (or by the UI for `markSeen`). Carries an `eventID` (idempotency), a `source` (hook/ax/ui/system), `observedAt`/`receivedAt` timestamps, and a `kind`.

### Reducer
The pure function `reduce(state, event) → state`. All state changes go through it; it has no I/O or side effects. See [state model](../architecture/state-model.md).

### MonitorState
The single immutable value representing everything the app knows: a dictionary of sessions plus a bounded history of applied event ids (for idempotency). `Sendable`, so it can pass between the store actor and the UI.

### The four state dimensions
- **ActivityState** — what the assistant is doing (`working`, `needsInput(reason)`, `turnFinished`, `idle`, `error`, `unknown`).
- **AttentionState** — whether you've seen the result (`seen`/`unseen`).
- **Confidence** — how sure we are (`exact`/`heuristic`/`unknown`).
- **Lifecycle** — whether the info is current (`live`/`stale`/`closed`).

### turnFinished
The current *reply* ended — **not** that the whole task is done.

### needsInput
The assistant is blocked on you, with a reason: `permission` (approve a tool), `question` (answer it), or `elicitation` (a dialog). It persists until a genuine positive follow-up.

### stale
"We had info, but after a restart/wake we haven't re-confirmed it." Always rendered `⚪?` — a stale session is **never** shown as a confident state. This is the project's central safety rule.

### markSeen / markStale
Non-hook events. `markSeen` = the UI confirming you looked (changes attention only). `markStale` = recovery marking a session unconfirmed after a restart/wake.

### SessionStore
The **actor** that serialises applying events and persisting state, and publishes state changes to the UI as an `AsyncStream`. See [SessionStoreKit](../modules/session-store-kit.md).

### AppModel
The `@MainActor` `ObservableObject` that consumes the store's stream and publishes the UI projections (status item, rows, diagnostics). The bridge from the actor world to the UI. See [AppCore](../modules/app-core.md).

### Projection
A pure function that turns state into what you see — the status-item title, the panel rows, the symbol for a session, the sort order. Lives in DomainCore (`StatusSymbol`/`SessionSort`) and [UIModel](../modules/ui-model.md).

### Accessory app
A macOS app with no Dock icon that lives in the menu bar (`.accessory` activation policy). AISessionMonitor is one — which is why the status-item menu must always offer Quit.

### AX / Accessibility
macOS's Accessibility API, used to inspect and control other apps' windows. Needed for window correlation and click-to-raise — deferred to **Plan 3**. The global hotkey deliberately uses Carbon instead, so it needs no AX permission.

### ServerHost / single-instance
[ServerHost](../modules/server-host.md) brings the server up and guarantees only one instance runs (via an atomic `flock`), so two copies can't clobber the shared `state.json`.

### Plan
One of the five sequential build phases (each with a spec + implementation plan). See the [roadmap](../roadmap.md).
