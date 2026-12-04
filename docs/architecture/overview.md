# Architecture overview

This page is the big picture: how the pieces fit, how data flows, and why the boundaries are where they are. Read it after the [top-level README](../README.md); read the [state model](state-model.md), [concurrency](concurrency.md), and [IPC & privacy](ipc-and-privacy.md) pages for the three hard parts.

## The shape in one sentence

A local agent-client hook, controlled runtime observer, OTel receiver or bounded
recovery adapter contributes content-free evidence to one ordered store, which
fuses it fail-closed, persists state schema V6 and renders a
**menu-bar item + panel**.

## App binary and minimal relay helper

The app/CLI executable is `aism`; packaged hooks use the sibling
`aism-relay`, which links only RelayKit and HookContract:

- **Headless subcommands** — `relay` (transition fallback), `emit`, `serve`, `status`, `providers`, `install-hooks`, `uninstall-hooks`. These run and exit; they never invoke AppKit APIs.
- **The app** — no argument (or `app`) launches the menu-bar application, which *is* the server (it runs the socket receiver in-process).
- **Hook helper** — `aism-relay` performs only bounded input, redaction, socket delivery and offline spooling without an AppKit/SwiftUI linkage.

See [cli-aism.md](../modules/cli-aism.md) and [relay-kit.md](../modules/relay-kit.md).
The executable location is re-resolved from the live process vnode so moving a
running bundle does not freeze provider hooks onto its launch path; see
[relay-path resilience](relay-path-resilience.md).

## The data-flow pipeline

```mermaid
flowchart LR
    CC[Local agent-client<br/>lifecycle hook] -->|hook JSON on stdin| R[aism-relay<br/>RelayKit]
    CR[Controlled Codex<br/>App Server] -->|JSON-RPC shape only| RB[Runtime bridge]
    OT[Loopback OTLP] -->|allowlisted attributes| OP[OTLP parser]
    LR[Bounded local rollout<br/>and process recovery] --> LS[Local source driver]
    EA[Explicit host adapter] -->|status-only event| R
    R -->|allowlist redaction<br/>HookContract| W[WireEvent]
    W -->|NDJSON over<br/>Unix socket 0600| S[EventSocketServer<br/>ServerKit]
    S -->|validate + rate-limit<br/>→ SessionEvent| ST[SessionStore actor<br/>SessionStoreKit]
    RB -->|content-free SessionEvent| ST
    OP -->|content-free SessionEvent| ST
    LS -->|content-free SessionEvent| ST
    LS -.->|usage samples, not state| AM
    LC[sleep/wake, process checks<br/>LifecycleKit] -->|system SessionEvents| ST
    ST -->|pure reduce, evidence writer<br/>DomainCore| MS[(MonitorState<br/>evidence per source)]
    MS -->|revisioned write-behind<br/>+ shutdown flush| P[state.json<br/>Persistence]
    MS -->|AsyncStream| AM[AppModel @MainActor<br/>AppCore]
    AM -->|project now<br/>SessionProjector| ES[(EffectiveSession)]
    ES -->|pure projections<br/>UIModel| UI[NSStatusItem + NSPanel<br/>AppKitUI]
```

Reading it left to right: the hook fires → the relay strips everything to an allowlisted `WireEvent` → it crosses the socket → the server validates it into a domain `SessionEvent` → the store applies it through the pure reducer, which writes per-source **evidence** into `MonitorState` (each session is a `SessionRecordV3`; the code keeps a source-compatible `SessionRecordV2` typealias during the transition, see [state-model.md](state-model.md)) → that state is persisted and streamed to the main-actor `AppModel`, which calls `SessionProjector.project(record, now:)` to deterministically fuse the evidence into an `EffectiveSession` (same evidence + same clock ⇒ identical output, see [state-model.md](state-model.md)) → which UIModel then turns into the strings/symbols the menu bar and panel show. `LifecycleKit`'s `LifecycleCoordinator` feeds the very same store through the identical `apply` path, as system-sourced events, so sleep/wake and process-liveness reconciliation are part of this one pipeline rather than a side channel.

The key property: **the trickiest logic (the reducer and the projector) is pure and central**, and everything around it is a source feeding events in or a consumer rendering state out.

Usage counters are a separate, in-memory display channel: `LocalSourceDriver` publishes `[storageKey: SessionUsageSample]` and `AppModel` joins them onto the compact rail's session hover cards. They never enter `MonitorState`, persistence, or the relay ([ADR-020](adr-020-session-usage-channel.md)).

For Codex, channel health is deliberately separate from session state. Hooks,
OTel, controlled runtime, local recovery and process liveness each report
configuration, observation time and evidence count. A configured hook remains
`configuredUnverified` until an event is actually observed. The ordinary board
does not display sensor provenance; it keeps the stable status vocabulary and
uses `unknown` for unresolved or conflicting evidence.

## Module map & dependencies

Modules are layered; dependencies only ever point downward (no cycles).

```mermaid
flowchart TD
    subgraph exe[Executable]
        CLI[AISMCLI · aism]
    end
    subgraph ui[UI layer]
        AppKitUI --> AppCore
        AppKitUI --> ServerHost
        AppKitUI --> LifecycleKit
        AppKitUI --> AccessibilityKit
        AppCore --> UIModel
        AppCore --> CorrelationCore
        AppCore --> AdapterCore
        AccessibilityKit --> AdapterCore
        AccessibilityKit --> DomainCore
    end
    subgraph core[Headless core]
        ServerHost --> ServerKit
        ServerHost --> SessionStoreKit
        ServerKit --> HookContract
        ServerKit --> SessionStoreKit
        RelayKit --> HookContract
        SessionStoreKit --> Persistence
        HookContract --> DomainCore
        Persistence --> DomainCore
        UIModel --> DomainCore
        LifecycleKit --> DomainCore
        CorrelationCore --> DomainCore
        AdapterCore --> DomainCore
        AdapterCore --> CorrelationCore
        InstallerKit
    end
    CLI --> AppKitUI
    CLI --> RelayKit
    CLI --> ServerHost
    CLI --> InstallerKit
```

| Layer | Modules | Role |
|---|---|---|
| **Headless core** | [DomainCore](../modules/domain-core.md), [HookContract](../modules/hook-contract.md), [Persistence](../modules/persistence.md), [SessionStoreKit](../modules/session-store-kit.md), [ServerKit](../modules/server-kit.md), [RelayKit](../modules/relay-kit.md), [InstallerKit](../modules/installer-kit.md), [LifecycleKit](../modules/lifecycle-kit.md), [CorrelationCore](../modules/correlation-core.md), [AdapterCore](../modules/adapter-core.md) | The logic that has no UI: state, events, reducer, socket, persistence, relay, hook installer, sleep/wake & process reconciliation, window-correlation scoring, window-candidate building and navigation planning. |
| **UI layer** | [UIModel](../modules/ui-model.md) (pure), [ServerHost](../modules/server-host.md), [AppCore](../modules/app-core.md), [AppKitUI](../modules/app-kit-ui.md), [AccessibilityKit](../modules/accessibility-kit.md) | Turns state into what you see. Only AppKitUI links AppKit; only AccessibilityKit links ApplicationServices/AXUIElement. |
| **Executable** | [AISMCLI](../modules/cli-aism.md) | The `aism` binary that dispatches into all of the above. |

Two modules were added in Phase C, both pure and both depending on **DomainCore only**:

- **LifecycleKit**: a deterministic sleep/wake and process-liveness state machine (`LifecycleCoordinator`). It has no clock and no system access of its own; it turns wake/tick/process-check inputs into normalized system `SessionEvent`s that flow through the same `SessionStore.apply` path as hook events (the actual `libproc` process check is a separate, untested glue type).
- **CorrelationCore**: a pure scorer (`CorrelationScorer`) that ranks candidate windows against a session (session-ID, process-identity, ancestry, workspace/cwd, project-name matches) into the `WindowResolution` contract that Phase D's Accessibility adapters will consume. It never touches Accessibility itself; it is tested purely against fixtures.

Two more modules were added in Phase D, forming the Accessibility navigation slice:

- **AdapterCore**: pure candidate-building and navigation logic (`WindowCandidateBuilder`, `NavigationPlanner`, `NavigationVerifier`), depending only on **DomainCore** and **CorrelationCore**. `WindowCandidateBuilder` is the privacy boundary for window titles: raw AX facts (`RawWindowFacts`, which does carry a `title`) go in, but the title is discarded there. `WindowFingerprint.workspaceToken` is a SHA-256 hash of the normalized workspace path, never the title, so no title survives past this one function.
- **AccessibilityKit**: the glue that talks to the public Accessibility API, depending on **AdapterCore** and **DomainCore**. It is the only module that imports `ApplicationServices`/`AXUIElement` (enforced by a source sweep, not just convention). Raw `AXUIElement` references live only in a process-local `AXWindowRegistry`; every other module receives an opaque `WindowToken`. There is no private or underscored Apple symbol in the production path.

The navigation data flow: permission-free WindowServer facts plus optional AX
facts → `WindowCandidateBuilder` (title dies here) → `CorrelationScorer` →
`WindowResolution` (live-only) → independently permissioned navigation
channels → `NavigationVerifier` → `markSeen` only after the exact target token
matches. Enumeration, blocking AX and actuation completion stay outside
MainActor. Each click owns an `attemptID`; stale attempts cannot publish.
Ambiguous targets never auto-navigate, except to the user's own verified
pick for that session (below; owner decision 2026-10-16), and a missing project opens in a new
window only after a separate explicit remedy click.

No window comes forward without a gesture. `NavigationActivationPolicy`
admits exactly two triggers, `sessionRowClick` and `remedyClick`; a
projection tick, the reconcile timer, an expiring toast, a pending return
and a late Accessibility grant are all refused by name, so a grant that
arrives minutes after the click that asked for it never resumes the jump.
That is enforced structurally rather than by convention: a source sweep
(`ClickOnlyWindowActivationTests`) fails the suite when the policy guard
disappears from the single entry point, when a call site passes a
non-gesture trigger, when `NavigationController.navigate` gains a caller
outside that entry point, or when foreign-application activation and
window raising appear in a file outside the audited navigation path.

There is no application-only navigation channel. Exact channels may bring a
host forward only as part of an attempt that subsequently verifies the target
window or, for a confirmed-live Apple Terminal session, reads the selected TTY
back exactly. Ambiguous, stale, unbound and wrong-window outcomes remain
refusals and never move another application's front window.

An ambiguous refusal offers "Fenster auswählen". It opens a native menu
(`WindowChooserMenu`) that lists the candidate windows by folder label only.
Windows sharing a name are numbered front to back, and no title or path is
shown. Nothing is raised until the user picks. The pick runs through the same
entry point as a remedy click (`startNavigation`, `remedyClick`), and only the
picked token moves: `NavigationController.navigate(storageKey:pickedWindow:)`
refreshes the scan, requires the token among the fresh candidates and uses
only the Accessibility channel. The target carries
`requiresExactWindowIdentity`, so on the VS Code family the Window-menu item
must match that window's exact current title, with no folder-name fallback.
That walk reads only the one top-level menu titled "Window" or "Fenster" and
refuses when no such menu or more than one exists, when any item in it could
not be read or the walk hit its depth or time limit, or when anything but one
item carries the exact title. A hidden entry might be the picked window.
Without Accessibility there is no chooser: an ambiguous refusal and a pick both
offer the Accessibility permission remedy instead, because only Accessibility
can raise a picked window. Seen still requires verification. A new
pick clears the previous one before it runs. After a
verified pick the controller remembers the session's window token in memory,
never on disk. The next click reuses it only while the resolution is still
ambiguous with that window among the candidates. Any other verdict at click
time (unique, unbound, stale, unavailable, or the window gone) drops it, and
so does a failed jump. The verdict found before the click's refresh counts
too, so a refresh cannot revive a pick that an unbound or stale verdict ended. A returning ambiguity then needs a new pick.
"Als gesehen markieren" appears in navigation feedback only when
`AppModel.canAcknowledge` says the click would change the session.

## Why these boundaries

- **Purity is pushed down.** DomainCore (the reducer) and UIModel (the projections) are pure and depend only on Foundation/DomainCore, so the hardest logic is exhaustively unit-tested and the untested surface is just the AppKit glue in AppKitUI.
- **The privacy boundary is a single choke point.** All redaction happens in HookContract's `wireEvent`; nothing downstream can re-introduce raw text because the `WireEvent` type has no field for it. See [ipc-and-privacy.md](ipc-and-privacy.md).
- **Concurrency is contained.** Session truth lives in one actor (`SessionStore`); the UI lives on the main actor; the socket server confines its state to one queue. Derived hover-card usage is an in-memory exception recorded in [ADR-020](adr-020-session-usage-channel.md). See [concurrency.md](concurrency.md).
- **The app is the server.** Rather than two processes, the menu-bar app runs the receiver in-process via ServerHost, with a single-instance flock so a stray `serve` can't fight it over the state file.

## Where things live on disk

| Path | What |
|---|---|
| `~/.config/ai-session-monitor/events.sock` | the Unix socket (mode `0600`) |
| `~/Library/Application Support/AISessionMonitor/state.json` | the persisted `MonitorState` |
| `~/.claude/settings.json` | where the relay hooks are installed (merged, backed up) |
| `~/.codex/hooks.json` | AISM-named native Codex handlers (merged, backed up, `0600`) |
| `~/.codex/config.toml` | independent loopback Codex OTel configuration |

(Paths are configurable via `--socket` / `--state` / `--settings` / `--provider-home`; acceptance runs can additionally isolate app preferences with `--preferences-suite`. `--provider-home` is the root for provider session files such as `.claude/` and `.codex/`.)

**Migration on load:** a v1, v2, v3, v4 or v5 `state.json` is upgraded to state
schema V6 in memory by `StateMigrator`. V3 parent IDs become heuristic link
evidence and cannot aggregate until freshly confirmed; V4 ordered parent links
are preserved while the ordered model-identity channel starts absent. V5
model evidence is preserved. Existing process identities survive without
invented source/time coordinates; fresh exact evidence can replace a legacy
binding. New process bindings carry an independent ordered evidence stamp.
Read-only inspection (`aism
status`) never touches the file. The writer path additionally copies the
original to a version-labelled `state.v<version>-backup-<uuid>.json` sidecar
before the next save overwrites `state.json`, so the pre-migration file is never
lost; only the newest five sidecars of each kind are kept. A `state.json` from
a newer AISM is moved aside unchanged as `state.newer-schema-v<N>-<uuid>.json`
and the empty start is reported, not mistaken for corruption.
