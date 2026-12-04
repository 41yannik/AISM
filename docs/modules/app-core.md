# AppCore module

The **bridge** between the `SessionStore` actor and the UI: a `@MainActor` `AppModel` that consumes the store's state stream, publishes the shared UIModel display projection, and coordinates verified navigation. It contains **no AppKit**, so it is fully unit-testable.

**Layer:** UI layer (`@MainActor`, no AppKit)  |  **Links AppKit:** no
**Depends on:** UIModel, DomainCore, Persistence, SessionStoreKit, ServerKit, InstallerKit, CorrelationCore, AdapterCore  |  **Used by:** AppKitUI
**Source:** `Sources/AppCore/`  |  **Tests:** `Tests/AppCoreTests/`

## Why it exists

The store lives on an actor; the UI lives on the main thread. Something has to sit on the main actor, pull ordered state updates off the store, turn them into the pure UIModel projections, and expose them as observable properties for AppKit/SwiftUI to render. That is `AppModel`. Keeping it AppKit-free means the reactive core of the UI (stream consumption, projection, mark-seen) is testable without launching a GUI — the untested surface is only the thin glue in [app-kit-ui.md](app-kit-ui.md).

## Public API

```swift
public struct DiagnosticsInputs {
    public var socketPath: String
    public var listening: () -> Bool
    public var serverDiagnostics: () -> ServerDiagnostics
    public var accessibilityTrusted: () -> Bool
    public var hooksInstalled: () -> Bool
    public var hotkeyStatus: () -> HotkeyDiagnosticsStatus
    public var signingStatus: SigningStatusValue
    public var productIdentity: ProductIdentity
}

@MainActor public final class AppModel: ObservableObject {
    @Published public private(set) var statusItem: StatusItemModel
    @Published public private(set) var rows: [SessionRowModel]
    @Published public private(set) var board: SessionBoardSnapshot
    @Published public private(set) var diagnostics: DiagnosticsModel
    public var diagnosticsSections: [DiagnosticsSection]   // computed, not published: projects diagnostics/fusion/shadow/telemetry/providerIntegrations/health/axHostLines fresh on every read via DiagnosticsProjection

    public init(store: SessionStore, diagnostics inputs: DiagnosticsInputs, now: @escaping () -> Date = { Date() })
    public func start() async         // prime from snapshot, then consume stateStream
    public func stop()                // cancel the stream task
    public func refresh()             // recompute time-derived projections (duration timer)
    public func markAllVisibleSeen()  // explicit command for completed sessions with an unseen internal acknowledgement
    public func drainPendingWork() async
    public func clearSessionData() async -> Bool
}
```

- **`AppModel`** — an `ObservableObject` publishing the projections (`statusItem`, `rows`, `board`, `diagnostics`). AppKit views observe these and re-render on change. `board` contains only the expanded table and legend. A separate in-memory usage stream enriches `rows` for compact hover cards: explicit account mode wins, then provider evidence; fresh subscription windows show remaining percent, API mode shows a fully covered price or falls back to session tokens. Costs retain the exact non-empty `totalsByModel` keys and bundled table version that produced them, separately from client-reported model evidence. Quota older than 15 minutes becomes unavailable. Nothing survives a restart.
- **`start()`** — primes the UI with `await store.snapshot()` (so the recovered/stale set is visible immediately at launch), then consumes `store.stateStream` with a single `for await` loop on the main actor. `SessionDisplayProjectionPipeline` is the one production/harness path for aggregation, rollout projection, rows, status and provider counters.
- **`markAllVisibleSeen()`** — explicit menu command; merely opening the panel or activating a host app never acknowledges sessions. A row click is marked seen only after verifier-grade target-token confirmation. The Terminal TTY channel is the narrow exception to token confirmation: it requires confirmed-live session liveness plus an independent selected-TTY read-back; AX frontmost-window evidence alone cannot acknowledge it.
- **`drainPendingWork()`** — deterministic barrier for the serial chain of user-triggered store mutations; lifecycle code and tests can wait without fixed sleeps.
- **`WindowResolutionService`** — MainActor façade over one serial `AXResolutionWorker` actor. Each run has a generation; only the latest redacted result can publish.
- **`NavigationController`** — assigns an `attemptID` per click; a newer click cancels all publication from the older one and, before its own first suspension, cancels the older attempt's still-running actuation. That second part is what the Terminal channel needs: its AppleScript is awaited to completion, so merely discarding the result left the obsolete script running and it still pulled focus to the tab the user had clicked away from. It starts cancellable channel actuations without blocking MainActor and checks at 0, 25, 75, 150, 300, 600 and 1,200 ms. Only exact token/project evidence marks seen. Structured `NavigationFeedback` provides executable remedies for permission, retry, manual selection, acknowledgement and explicit new-window opening.
- **Refusal recovery** — ambiguous, stale, unbound and wrong-window outcomes
  never activate an application as a fallback. The sole structured exception
  is a confirmed-live Apple Terminal session with a plausible TTY: Terminal
  resolves that exact tab identifier and must independently read it back before
  `seen` is possible. Missing liveness fails closed.
- **Permission recovery** — after free resolution fails, editor sessions whose
  WindowServer project titles are permission-gated request Screen Recording
  once from the click; Accessibility and Terminal Automation keep their
  separate remedies and settings links.
- **`clearSessionData()`** — delegates the user action to the store and reports success without exposing persistence error types to SwiftUI.
- **`refresh()`** — recomputes the time-derived projections (durations) without a new event; driven by a 1 s timer only while the panel is visible, to keep idle CPU low.
- **`DiagnosticsInputs`** — closures that supply the live diagnostics values (AX trust, hooks installed, server counters, four-valued hotkey status), plus fixed signature and source identity. Injecting them is what keeps `AppModel` free of AppKit and system-permission calls, so tests pass fakes.
- **`OnboardingSetupModel`** — coordinator of the three setup pages. Persists only the current page and, at the end, `onboardingCompleted`. Leaving the tools page applies the integration consent once through `OnboardingIntegrationControlling` (production: `SettingsModelOnboardingIntegration`): yes = `installHooks` plus a provider reconcile, no = `SettingsModel.declineIntegration()` (the existing "Entfernen" plus the standing opt-out, and the launch offer counts as answered). A decline that cannot be recorded keeps setup on the tools page; a failed install is shown, does not trap the user and is retried on the next Weiter. Re-running the introduction applies nothing unless the answer changes. The self-test is non-blocking (`OnboardingSelfTestSummary`: notRun, running, passed, failed with per-check failure wording, integrationDeclined; the last two are warnings and never read as passed).
- **`OnboardingFeaturesProjection` / `OnboardingToolsProjection`** — pure projections for pages 3 and 2. The features rows come from the live permission models; Automation always reports `askedOnUse`. The tools overview reuses `ProviderSettingsProjection` and is fed local integration status only.
- **`ProviderSetupOptOutPolicy.mayReconcileUnattended(optedOut:onboardingPending:)`** — no unattended write while an opt-out stands or while first-run setup has not asked for the consent (`SettingsStore.integrationConsentPending`). The same gate covers all unattended writers: the launch/wake reconcile, the 60 s provider tick, `IntegrationGuardian` (`Hooks.mayRepair`) and the headless `aism serve` reconcile (`mayReconcileUnattended(settings:)`, which writes nothing when the settings cannot be read).
- **`DoctorReport`** — the pure decision behind `aism doctor`. `build(inputs:)` takes read-only closures (provider hook status, `RelayPathCheck`, `StableRelay.isUsable`, the relay `self-test` child shared with `OnboardingSelfTestService`, `FileStateStore.inspect`, `lstat` facts for the socket and spool, the `SettingsStore` opt-out evidence per domain, `ProviderVersionDetector.isClientDetected`) and returns `{id, ok, reason}` checks. Reasons are `DoctorReason` raw values only, check ids are built from the fixed provider catalog, so no provider text, child output, title, key or path can reach the output. A recorded opt-out or a pending integration consent turns absent hooks, the absent Claude relay entry and, while nothing is configured, the absent stable copy into passing `optedOut`/`consentPending` checks; broken configurations still fail. There is deliberately no in-app surface for it.
- **`OnboardingSelfTestService`** — combines hook status, exact relay path, the bundled relay's spawned `self-test`, socket response and `SessionStore.health` into five actionable check results. The child probe uses a closed failure vocabulary: every known socket failure has localised copy, while unknown or raw stderr is replaced by one generic sentence and never rendered. Its success row claims only that the child reported a successful probe; nonce generation and verification remain inside the child.

## How it fits in

Sits between [session-store-kit.md](session-store-kit.md) (it consumes `stateStream` and calls `apply` for mark-seen) and [app-kit-ui.md](app-kit-ui.md) (which constructs the `AppModel`, provides real `DiagnosticsInputs`, and renders the published projections). Projections come from [ui-model.md](ui-model.md); the diagnostics closures read [server-kit.md](server-kit.md) counters and [installer-kit.md](installer-kit.md) state.

## Invariants & gotchas

- **Single ordered consumer.** Exactly one `for await` on `stateStream`, on the main actor, so UI updates apply in order and never stick on a stale state.
- **`@MainActor` throughout.** All published state is main-actor isolated; the AppKit glue that drives `AppModel` must also be main-actor (see [concurrency.md](../architecture/concurrency.md)).
- **No AppKit / no permissions inline.** Everything environment-specific arrives via `DiagnosticsInputs` closures, which is why this module has no AppKit dependency and stays testable.
- **No silent navigation failure.** Permission-free channels run first. Cache repair occurs once, grants are requested only from the explicit click, and failure ends in a safe automatic fallback or a concrete `NavigationRemedy`.
- **No frozen relay location.** `SettingsModel` accepts a live invocation
  source and consults it for every status, install, repair and removal. A model
  created before a bundle move therefore repairs to the current location. It
  also refreshes provider integration results from an injected local source so
  Settings never substitutes a static support claim for current configuration.
- **Prime + stream.** The explicit snapshot prime plus the stream's own initial buffered element together guarantee the launch UI is never briefly empty.
- **Session model is not price model.** `makeUsagePresentation` never attributes a
  cost to `MetadataEvidence.modelIdentity`. It prices `SessionUsageSample`
  buckets and projects the two facts separately, including when they disagree.

## Tests

`Tests/AppCoreTests/` runs `AppModel` on the main actor against a real in-memory `SessionStore`. It also verifies explicit usage-cost gaps and mismatching session/priced models, AX generation ordering, onboarding gates/skip precedence/self-test mapping, MainActor responsiveness, overlapping clicks, immediate verification, channel fallback/remedies, navigation transactions and local data deletion. `swift test --filter OnboardingSelfTestSocketEndToEndTests` selects the real bundled-relay/Unix-receiver proof, including state neutrality and the guarantee that `self-test` does not read provider stdin.
