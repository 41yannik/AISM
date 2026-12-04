# UIModel module

All the **pure UI logic** — turning a `MonitorState` into the exact strings, symbols, rows, placement and formats the UI shows — with no AppKit and no threading. It is the testable "view model" layer.

**Layer:** UI layer (pure projections)  |  **Links AppKit:** no
**Depends on:** DomainCore  |  **Used by:** AppCore, AppKitUI
**Source:** `Sources/UIModel/`  |  **Tests:** `Tests/UIModelTests/`

## Why it exists

The AppKit/SwiftUI layer is glue that is hard to unit-test. So every decision the UI makes — what the menu-bar title says, which rows appear and how they're labelled, where the panel sits when a screen is disconnected, how a duration reads, whether a hotkey string is valid — is factored out into these pure functions. That keeps the untested surface tiny and pushes all the logic into a suite that runs in milliseconds. It depends only on [domain-core.md](domain-core.md).

## Public API

### Shared display projection (`SessionDisplayProjection.swift`)

```swift
public final class SessionDisplayProjectionPipeline {
    public func project(state: MonitorState, now: Date) -> SessionDisplayProjection
}
```

This is the productive, UI-free read path shared by `AppModel` and
`LoadHarness`: aggregation cache, effective rollout projection, row/status
derivation and provider counters are computed once behind the same interface.
The load benchmark can therefore no longer drift into a hand-written copy of
the UI path.

### Status semantics (`StatusItemModel.swift`)

```swift
public struct StatusItemModel: Equatable {
    public let badges: [StatusBadge]
    public let accessibleLabel: String  // e.g. "2 arbeitet, 1 braucht Eingabe, 1 fertig"
    public var showsPlaceholderGlyph: Bool { badges.isEmpty }
}
public enum StatusItemProjection { public static func make(_ sessions: [EffectiveSession]) -> StatusItemModel }
```

Counts only **live** sessions (stale is not counted) in five categories —
needs-input, error, working, finished and uncertain. A finished session stays
finished after acknowledgement; `AttentionState` is not a visible category.
The visible macOS status item renders these as compact beacons: red for busy,
yellow for attention, green for ready and graphite for uncertain.

### Panel rows (`PanelViewModel.swift`)

```swift
public struct SessionRowModel: Equatable, Identifiable {
    public let id: String            // storageKey
    public let signalState: SessionSignalState
    public let name, providerName, activityLabel, durationText, confidenceText, accessibilityLabel: String
    public let sessionHint: String?
    public var usage: SessionUsagePresentation? // hover-only, in memory
}
public enum PanelViewModel { public static func rows(_ state: MonitorState, now: Date) -> [SessionRowModel] }
```

Builds the panel's cards from the sessions that `SessionSort.shouldPresent` keeps (closed hidden) and orders them with `PanelOrdering`, left to right: finished (newest finish first, `activityChangedAt` clamped to now; resting finishes simply sort after fresh ones), needs-input, error, background work, working, uncertain (no time key, so it can neither jitter nor imply a precision it lacks) and inactive last. `SessionSort` keeps the urgency order for the CLI and diagnostics, and the menu-bar badges keep it too; the rail order is the owner's explicit wish, so a clipped rail can hide an urgent dot that the menu bar still shows. `PanelOrderLatch` (used by `AppModel`) moves a dot on a state change only after the new state lasted 3 s, and freezes the order of the dots shown while the pointer is over a dot, appending any new dot until the freeze ends. Manual check, not automatable here: with the hover card open, let another session finish; the shown dots must not move, and `HoverCardCoordinator.refresh` re-presents the card for the same row id on the next tick (it resolves rows by id, never by index). The board legend uses the same order. Project and provider remain separate: sessions from Claude Code and Codex in the same repository become independent cards with the same project title and explicit provider labels. Parallel sessions of the same provider add a short session hint. `SessionSignalState` drives the non-emoji beacon; stale or unknown evidence is always `uncertain` and labelled "veraltet" or "unbekannt".

The content-free hover detail starts with the project, then an emphatic status
and duration. It then exposes only already available operational metadata:
provider, session age when known, last confirmation, shortened session ID,
workspace, working directory when different, TTY when present, confidence and
a stale hint. Attention state, prompts and response contents are never exposed.
An optional `SessionUsagePresentation` follows that table: provider-account
quota windows (one per reported window) or exact session tokens; there is no
price anywhere. The expanded board projection deliberately drops it.

Optional **Chat** line directly under the project name (one line, capped at
48 characters by `PanelViewModel.cappedChatTitle`) may show a
sanitized session display label from allowlisted provider title fields only;
omit the line when unknown. Policy:
[session-display-label.md](../architecture/session-display-label.md).

### Horizontal panel presentation (`PanelPresentation.swift`)

`PanelLayerMode` is an internal mapping (`overlay` / `currentDesktop`) for the
controller and tests; the product panel is always overlay and has no layer
toggle. `HorizontalPanelLayout` describes a 52-point signal rail: 24-point
header, 22-point signal slots, 4-point spacing, 10-point horizontal padding and
6 points below the signals. The width follows the content (at most twelve ideal
slots, soft-capped at `overviewMaxWidth = 560`) and never drops below chrome
plus one signal (`absoluteMinimumWidth = 154`, `headerMinimumWidth` without a
brand-icon slot). Height stays chrome-locked. With no sessions,
`emptyStateSize(for:)` picks the box from the state: a title-only state
(`EmptyStateKind.isTitleOnly`, today only `noSessions`, "Keine Sessions") gets
the populated rail's 154 × 52 and is drawn in the dot row; every state with a
detail line or an action keeps the card, `emptyStateCardWidth = 270` by
`emptyStateCardHeight = headerHeight + 72`. A change between the two at zero
sessions resizes the principal window; with sessions the empty state never
affects its size. The user cannot drag the size. Horizontal scrolling
appears when more sessions exist than fit in the window width.

Health, navigation feedback and return-to-origin content is deliberately not
part of a populated rail's size. `PanelAccessoryLayout` positions its
separate window at the principal panel's trailing edge, prefers the space below
and flips above at a screen edge. These transient states are geometry-neutral
for a fixed session count.

Empty-state presentation lives in `EmptyStateKind`: healthy `noSessions`, the
neutral same-launch `stateRecovered` notice, plus setup/health problems that
always outrank both. Recovery opens Diagnostics and never marks tracking dead;
with visible rows it appears in the separate neutral health accessory. A
finished row turns violet „inaktiv" after 15 minutes and leaves presentation
after 60 minutes; closed rows leave immediately. This presentation retirement
never changes lifecycle. Problem empty states use a **neutral** beacon, never
ready green.

### Signal strength and pulse (`SignalPalette.swift`)

Two tiers only: a coloured (vouched live) dot always draws at full strength;
the neutral/uncertain dot is the only reduced tier (hue + stillness).
`PulseSpec` is a glow breath (`minGlowOpacity` / `maxGlowOpacity`); the halo is
a radial gradient whose opacity animates, and the dot diameter never scales.
Normative product rules: [panel-ui-design](../architecture/panel-ui-design.md).

### Presentation mode (`SessionBoard.swift`)

```swift
public enum PanelPresentationMode: String { case compact, board }

public enum PanelPresentationPolicy {
    public static func size(for: PanelPresentationMode, sessionCount: Int, availableWidth: CGFloat) -> CGSize
    public static let modeAfterHide: PanelPresentationMode   // always .compact
    public static func showsExpand(_ mode: PanelPresentationMode) -> Bool
    public static func showsCollapse(_ mode: PanelPresentationMode) -> Bool
    public static func showsHoverCards(_ mode: PanelPresentationMode) -> Bool
}
```

Every rule that depends on which mode the panel is in, kept pure. It lives here
rather than in `PanelController` because no test builds an `NSPanel`, so the
controller is covered through pure statics; a rule inside it would be a rule
nobody can check. Board geometry is fixed (`SessionBoardLayout`: 760×440,
168-point sidebar) and deliberately independent of the session count. Usage
belongs exclusively to compact session hover cards.

Board dots use the same two-tier strength and contrast / differentiate-without-
colour inputs as the rail.

### Settings geometry (`SettingsWindowLayout.swift`)

The window constants live in UIModel so proportions are unit-tested without
AppKit: the Settings window opens at 820×600 (`windowWidth` × `windowHeight`)
with a 720×480 minimum, plus the sidebar widths. `width` 620 is the width the
diagnostics window shares (its height is `DiagnosticsWindowLayout.height`,
640), together with content padding, card padding/spacing and the 150 pt label
column; `height` 540 and `tabChipHeight` are left over from the old fixed
window and nothing reads them. AppKitUI draws Settings as a
`NavigationSplitView` with a sidebar `List` of `SettingsPane` pages and a
grouped `Form` per page.

### Hotkey capture (`HotkeyConfig.swift`)

`HotkeyConfig.capturedSpec` maps a raw key event to the same spec string the
existing validation path accepts. AppKitUI's `HotkeyRecorder` only owns the
NSEvent monitor and three-way teardown (Escape, page disappear, window close).

### Board projection and host labels (`SessionBoard.swift`)

`SessionBoardProjection` turns `[SessionRowModel]` into the board snapshot:
table rows and legend counts per signal state. Usage is deliberately absent
from the large board and belongs only to the hovered compact session card.
`SessionUsagePresentation` separates provider-account quota from session-local
counters. Its `SessionUsageMetric` rows carry exact values and an optional
remaining fraction for the quota bar; provenance keeps an incomplete counter,
an unavailable price, the reported client model and the static price basis
visibly distinct. The reported client model is never used for pricing.

`HostWindowLabelCache` memoises the board's „Fenster" column. Resolving it asks
libproc for an executable path per PID in the session's process tree, and rows
are projected every second while the panel is open. The memo re-resolves only
when the process tree, host program or TTY changes and forgets sessions that
disappeared, so it cannot outgrow the screen. `PanelViewModel.rows` takes the
resulting labels as an argument and stays free of syscalls.

Codex is currently the only provider with verified local account-quota
semantics. Claude exposes session counters. Grok quota remains unregistered
until its local billing fields have been verified against a real client; a
synthetic fixture is not sufficient evidence for an exact remaining limit.

**Panel UI policy (normative):** the four semantic
panel-dot families (ready green `#00FF7A`, attention yellow `#FFE600`, busy red
`#FF5261`, neutral graphite `#8A8F94` on dark), two-tier strength, glow-breath
pulse, overview soft width and slot caps (no free resize), and the Stilbook 7.3
conflict note are defined in
[panel-ui-design](../architecture/panel-ui-design.md).

### Labels & formatting (`ActivityLabel.swift`, `DurationFormatter.swift`)

```swift
public enum ActivityLabel {
    public static func short(_ activity: ActivityState) -> String            // "arbeitet", "braucht Freigabe", …
    public static func category(_ activity: ActivityState, attention: AttentionState) -> String?  // plural stem, nil if not counted
}
public enum DurationFormatter { public static func string(since start: Date, now: Date) -> String }  // "5s", "3m", "1h 4m"
```

German user-facing wording (the UI is German; the code is English) and a clock-injected duration formatter that clamps negatives to `"0s"`.

### Panel placement (`PanelPlacement.swift`)

```swift
public struct ScreenFrame: Equatable { public let id: String; public let visibleFrame: CGRect }
public struct PanelPosition: Codable, Equatable {
    public let screenUUID: String
    public let frame: CGRect
    /// Always false since the panel stopped being user-resizable. Kept one
    /// release so a downgrade can still decode a saved position.
    public var userSized: Bool
}
public enum PanelPlacement {
    public static func resolve(saved: PanelPosition?, screens: [ScreenFrame], fallback: ScreenFrame, panelSize: CGSize) -> CGRect
    public static func resizedFrame(current: CGRect, targetSize: CGSize, visibleFrame: CGRect) -> CGRect
}
```

Pure geometry: given a saved position (keyed by stable display UUID) and the *current* screens, returns a frame guaranteed to sit fully on-screen. Adaptive resizing anchors the nearest horizontal screen edge and the panel's top edge, preventing width changes from making a deliberately positioned panel jump.

### Hotkey config (`HotkeyConfig.swift`)

```swift
public enum HotkeyParseError: Error, Equatable { case empty, noModifier, unknownKey(String) }
public struct HotkeyConfig: Equatable {
    public let keyCode: UInt32          // Carbon virtual keycode
    public let carbonModifiers: UInt32  // cmdKey|optionKey bitmask
    public let display: String          // "⌥⌘M"
    public static let defaultToggle: HotkeyConfig       // "⌥⌘M"
    public static func parse(_ spec: String) throws -> HotkeyConfig
}
```

Parses a spec like `"cmd+opt+m"` into the Carbon keycode + modifier bitmask the hotkey registration needs, plus a canonical display string. The Carbon constants are duplicated as plain numbers so UIModel stays free of any Carbon/AppKit import.

### Diagnostics model (`DiagnosticsModel.swift`)

```swift
public enum HotkeyDiagnosticsStatus: Equatable, Sendable {
    case registered, disabled, conflict, failed
}

public struct DiagnosticsModel: Equatable {
    public let accessibilityTrusted, hooksInstalled, listening: Bool
    public let hotkeyStatus: HotkeyDiagnosticsStatus
    public let sourceRevision: String
    public let sourceState: SourceState
    public let socketPath: String
    public let acceptedEvents, droppedEvents: Int
    public let lastEventAt: Date?
    public let lastSocketError: String?
    public func displayLines(now: Date) -> [(label: String, value: String)]
}
```

Holds the raw diagnostics values and owns the German label/value formatting the diagnostics window renders.

`DiagnosticsRow`/`DiagnosticsSection` (same file) are the plain, module-agnostic shapes the diagnostics window's other seven sources of data (fusion, shadow, telemetry, provider integrations, navigation outcomes, health, window integration) are projected into — `label`/`value`/`indented`, and a card's `title`/`rows`/`emptyNotice`. UIModel only defines the shape; [app-core.md](app-core.md)'s `DiagnosticsProjection` does the projecting, since the source types span InstallerKit and Persistence, which UIModel does not depend on. `DiagnosticsWindowLayout.swift` holds the two constants specific to that window (`channelIndent`, `height`); everything else it shares with `SettingsWindowLayout` directly rather than a parallel constant.

### Einstellungen und Produktidentität

`SettingsStore` persists both hotkeys, `PanelLayerMode`, the current onboarding page (`onboardingSetupStep`, read through `OnboardingStep.restoring`, which migrates the values the old three-step wizard stored) and explicit completion through an injected key-value boundary. `PreferenceDomainPolicy` plus `SettingsStore.persisted(…)` are the single place that decides WHICH domain those values live in, shared by the app delegate and the CLI so one binary cannot address two domains: a process that already owns the product domain (the packaged app and the CLI inside its bundle) reaches it through the standard domain, everything else names it as a suite, and an explicitly requested suite is always opened by name so an unopenable one keeps failing closed instead of silently falling back. `OnboardingStep`/`OnboardingState` own the pure page progression and consent rule (`consentToApply`), `OnboardingChoices` the setup copy and the Settings location of every choice, and `SettingsStore.integrationConsentPending` the first-run write gate. `ProductIdentity` groups version, build, bundle ID, release channel, source revision and source state (`clean`, `dirty`, `unknown`) for About, Settings and diagnostics; production values come from the signed bundle and tests may inject them directly.

## How it fits in

UIModel is consumed by [app-core.md](app-core.md)'s `AppModel`, which publishes the shared display projection whenever state changes, by `LoadHarness` for production-equivalent read measurements, and by [app-kit-ui.md](app-kit-ui.md) for placement geometry and hotkeys. It reads only [domain-core.md](domain-core.md) types.

## Invariants & gotchas

- **Pure and AppKit-free.** Only Foundation/CoreGraphics; `CGRect` comes via Foundation, not AppKit — that's why placement geometry lives here and stays testable.
- **Stale is never confident** in either projection: the counter skips stale sessions, and rows force `⚪?` + "veraltet".
- **Colour is never the only carrier.** Beacon ring patterns are paired with activity text and a complete VoiceOver label.
- **A visible list is no evidence of health.** `EmptyStateProjection` emits its dead causes (`hostDegraded`, `hooksDisabledGlobally`, `integrationPointsElsewhere`, `integrationBrokenTarget`) even when rows are present, because the transcript readers keep the rail populated while the hook chain is dead. Only the partial causes stay quiet then. `EmptyStateKind.indicatesDeadTracking` is the one predicate for that split, and `StatusItemModel.trackingIsDead` carries the same verdict to the menu bar. See invariant 8 in [state-model.md](../architecture/state-model.md).
- **A session earns its signal at the first turn.** `SignalVisibility.carriesSignal` hides a session that has only ever announced itself (`firstPromptAt == nil` **and** `activity == .idle`). Both halves are required: the field alone would hide sessions recovered from older state, `idle` alone would hide one that legitimately went idle after working. The rail and the counter call the same predicate, so they cannot disagree.

## Tests

`Tests/UIModelTests/` has a focused test per file: label wording, duration boundaries, the status counter (including the zero/placeholder and stale-not-counted cases), row projection + stale override, placement clamping/offscreen/recenter, hotkey parsing + errors, and the diagnostics display lines.
