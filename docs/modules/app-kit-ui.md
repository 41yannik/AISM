# AppKitUI module

The **only AppKit/SwiftUI-linking target**: the thin glue that turns `AppModel`'s published projections into an actual menu-bar item, floating panel, diagnostics window, and global hotkey — plus the app's lifecycle and clean shutdown.

**Layer:** UI layer (links AppKit/SwiftUI)  |  **Links AppKit:** yes
**Depends on:** AppCore, UIModel, ServerHost, + core targets  |  **Used by:** AISMCLI (the `app`/no-arg launch)
**Source:** `Sources/AppKitUI/`  |  **Tests:** `Tests/AppKitUITests/` plus functional smoke runs

## Why it exists

Every remaining decision has been pushed into pure, tested modules ([ui-model.md](ui-model.md), [app-core.md](app-core.md)); what's left is unavoidable AppKit wiring — creating an `NSStatusItem`, configuring an `NSPanel`, registering a Carbon hotkey, handling signals. That wiring can't be unit-tested meaningfully, so it is kept deliberately thin and isolated in this one target, and verified by building it and running the real app (a "smoke run"). It is also the only place that touches `NSApplication`.

## Public API

```swift
public struct AppConfig {
    public var socketPath: String
    public var stateURL: URL
    public var settingsURL: URL
    public var preferencesSuiteName: String?
    public var legacyPreferencesSuiteName: String?
    public var relayCommand: String
}

public enum AppRunner {
    @MainActor public static func runApp(config: AppConfig) -> Never   // boots NSApplication, blocks, exits
}

@MainActor public final class AppDelegate: NSObject, NSApplicationDelegate { … }
@MainActor public final class StatusItemController: NSObject { … }
```

- **`AppRunner.runApp(config:)`** — the entry point the CLI calls for the app. Sets the accessory activation policy (menu-bar app, no Dock icon), installs the `AppDelegate`, installs signal handlers, and runs the app loop.
- **`AppConfig`** — the paths and relay command the app needs (socket, state file, `~/.claude/settings.json`, and the `"<binary> relay"` command used for the "hooks installed?" diagnostic). Optional canonical and legacy preference-suite names keep acceptance tests isolated while exercising the cross-process opt-out union.
- **`AppDelegate`** — on launch: brings up the server via `ServerHost.start` (exits with a message if already running), builds the real `DiagnosticsInputs`, creates the `AppModel`, and wires the status item, panel and hotkey. On terminate (and on `SIGTERM`/`SIGINT`): stops the server and unlinks the socket.
- **`StatusItemController`** — owns a square `NSStatusItem`: always renders the
  same neutral Session-Monitor glyph while its accessibility label retains the
  live semantic summary, toggles the panel on primary click, and shows a menu
  (Diagnose…, Quit) on right/control click. Session dots and counters never
  occupy the macOS menu bar.

### Internal components (the substance of the module)

- **`PanelController`** — the non-activating horizontal `NSPanel`: sized to its
  content, movable through an explicit header drag region and placed via
  `PanelPlacement`, but not user-resizable. Compact width follows the signal
  count, board mode is the fixed `SessionBoardLayout.size`, and both are locked
  through `lockSize`. The panel always floats across Spaces and
  full-screen; there is no layer choice to make. Outside clicks never dismiss
  it; Escape and explicit close do. Escape is a **local** key monitor only; a
  global Escape in another app must not hide the panel. **Hover is a session
  it owns:**
  `PanelChromeModel.hoveredRowID` is the only published hover truth for both
  highlight and detail card. Identified enter/exit transitions transfer
  ownership on enter and ignore stale exits from overlapping neighboring hit
  areas. `clearHoverSession` clears the ID and hides the card immediately on
  hide, show, and every board-mode change. While a row is hovered, a 1 Hz
  `rows` subscription refreshes the open card through
  `SessionInfoWindow.updateContent` without re-placing.
  `PanelHoverPolicy` / `PanelPresentationPolicy` gate cards and highlight to
  compact only; board mode has no hover cards. The card renders an optional,
  hairline-separated usage section below its provider metadata: account quota
  includes a neutral remaining bar, while technical values use System Mono and
  never add a second status colour. When navigation feedback or pending-return
  toasts cover the 52 pt rail,
  `hoverBlockedByChromeOverlay` suppresses the **card** only (row id is kept so
  the card can return when the accessory clears). The transient content itself
  is hosted by a separate borderless, non-activating child `NSPanel`, aligned
  below the principal trailing edge and flipped above near a screen edge. It
  therefore cannot cover or resize the rail; its priority is navigation,
  return, then health.
- **`PanelRootView`** (SwiftUI) — switches the one panel between its two
  presentation modes. Every rule about which mode shows what lives in
  `PanelPresentationPolicy` (UIModel), not here, because an `NSPanel` cannot be
  built in a test and a pure policy can. Forwards rail hover enter/exit to
  `PanelController` without owning session state.
- **`PanelAccessoryView`** (SwiftUI) — renders mutually exclusive navigation,
  return-to-origin or populated-panel health content in the controller's
  accessory window. Health receives the complete `HealthBannerPresentation`:
  a monitor-wide outage names its cause with alarm emphasis („Speichern
  schlägt fehl", „Hooks sind deaktiviert", „Statusquelle veraltet",
  „Statusanbindung defekt"), while a Claude-only hook loss says „Claude Code
  ist stumm". Its VoiceOver label preserves the same scope instead of
  re-deriving it from the bare cause. Causes that never interrupt a populated
  list, `hooksMissing` among them, cannot be presented as a banner at all: the
  initializer refuses them, so there is no wording for a state the product
  does not reach.
- **`SessionBoardView`** (SwiftUI) — the expanded 760×440 board: status legend
  with counts on the left, a session table (status, session, window, time,
  „Öffnen") in the middle, with no usage dashboard or footer strip. It takes a
  projected `SessionBoardSnapshot` rather than the `AppModel`, so the render
  harness photographs the real view. Row click and „Öffnen" both call the same
  `navigate`. Ordinary rows remain navigable even when current window
  resolution is stale; only a structurally unbindable subagent aggregate with
  no retained member binding disables the jump. German only in v1.
- **`PanelContentView`** (SwiftUI) — the 52-point rail: one glowing signal per
  session, without a signal container. Every signal remains visible at the
  smallest permissible width; scrolling is only a screen-width fallback.
  Every empty state uses the same 270 pt width and `headerHeight + 72` height so
  a changing diagnosis does not move the principal window.
  Option-click acknowledges. The halo is a composited radial gradient; the
  pulse is a glow breath (opacity only) in `CAShapeLayer` animations inside
  `SignalLayerNSView`, so pulsing does not invalidate the SwiftUI view tree or
  scale a rasterized shadow. Reduced Motion, Reduced Transparency and increased
  contrast receive dedicated rendering paths, and the pulse stops entirely
  while the panel is hidden. Chip enter/exit uses AppKit
  **`SessionChipHoverView`** (`NSTrackingArea` with `.activeAlways`), not
  SwiftUI `.onHover`: non-activating accessory panels drop SwiftUI tracking
  until `orderOut`/`orderFront`. Tracking areas are rebuilt in place on
  show, programmatic resize, app deactivate, and space change, without
  toggling the panel. Hover is on the outer tracking surface; the
  navigate control may be disabled independently, so non-navigable rows still
  open the detail card. Session cards receive `isHovered` from the central
  `PanelChromeModel.hoveredRowID`; they keep no parallel local hover state.
- **`PanelHeaderView`** — compact title, expand/collapse for the Session Board,
  the settings gear and the close control. No decorative brand icon and no
  layer toggle: the panel always floats. Repairs and permissions live behind
  the gear in the settings window, not in a header warning capsule.
  Three-signal colour policy, two-tier strength and panel size caps are
  normative in [panel-ui-design](../architecture/panel-ui-design.md).
- **`SessionInfoWindow`** (AppKit + SwiftUI) — a borderless, nonactivating
  panel at `.popUpMenu` level with an interactive native scroll view. Pure
  `SessionInfoPlacement.frame` bounds the viewport to the selected display;
  natural content is measured offscreen at the rail width (minimum rail 199 pt,
  clamped if the display is narrower). The full document scrolls, including the
  headline. Same-session refresh preserves its offset, new sessions reset it,
  and content/viewport changes clamp it after layout. `present` re-reads the
  live rail frame and keeps hosting sizing disabled. Card tracking transfers
  hover ownership across the gap; hiding an overlay-covered card drops a
  card-held owner so it cannot resurrect after dismissal. Row-held ownership
  is retained for an overlay refresh. Long titles/paths retain their existing
  line truncation. Physical pointer, keyboard/VoiceOver and display acceptance
  are still open. The
  project header shows the project name as the title (no label) and, when an
  allowlisted sanitized provider title is projected as `SessionDetail` line
  `Chat`, one chat-title line under it (omitted entirely when unknown; never
  UUID or prompt fallback). Metadata below covers provider (`KI`), session age
  (`Sitzung`), the host window (`Fenster`) and an optional TTY; `Chat` is
  excluded from that grid so it is not duplicated. `startedAt` is absent rather than invented when
  only hooks reported the session. Policy:
  [session-display-label](../architecture/session-display-label.md).
- **`GlobalHotkey`** — registers one identified Carbon hotkey (default ⌥⌘M)
  that toggles the panel. It needs no Accessibility permission. While the
  settings hotkey recorder is capturing, registration is suspended so the chord
  under test is not swallowed, then restored on cancel or failed apply.
- **`HotkeyRecorder`** — small AppKit capture surface for the hotkey settings
  page: press the button, press the chord, done. Three-way teardown (Escape,
  page disappear, window close). Chord mapping is pure UIModel
  (`HotkeyConfig.capturedSpec`) and reuses the existing `applyHotkeySpec` path.
- **`DiagnosticsWindowController` / `DiagnosticsView` / `DiagnosticsSectionsView`**
  — a normal window opened from the status menu, dark glass through
  `GlassWindow` like Settings, 620×640 (`SettingsWindowLayout.width`,
  `DiagnosticsWindowLayout.height`). `AppModel
  .diagnosticsSections` projects eight published properties into
  `[DiagnosticsSection]` through `DiagnosticsProjection` (AppCore) before
  `DiagnosticsView` ever sees them, the same reasoning `SessionBoardView`
  established for the board: `DiagnosticsSectionsView` takes the plain
  section list, not `AppModel`, so the render harness can photograph it from a
  fixture. Reuses `SettingsCard`/`SettingsTab`/`SettingsLabeledRow`/
  `SettingsRowDivider` from `SettingsCardChrome.swift` (the labelled row uses
  the 150 pt `SettingsWindowLayout.labelColumnWidth`) rather than a parallel
  card language; a channel row indents under its provider row via
  `DiagnosticsWindowLayout.channelIndent`, not the leading-space label hack it
  replaced.
- **`OnboardingWindowController` / `OnboardingView` / `OnboardingActions`** — first-run setup in the settings window's chrome: dark glass through `GlassWindow` (no longer the system appearance since 2026-10-03), native grouped forms, the recorded `SettingsButton`/`SettingsToggle`/`SettingsPicker` controls and the panel's `SignalButton`. Three pages (the "Willkommen" step titled "Deine KI-Sessions. Lokal im Blick.", Deine Tools, Funktionen), each fitting the 720×574 minimum content size without scrolling (the window is then 606 pt tall, because the transparent title bar sits above the content). All logic lives in `OnboardingSetupModel` ([app-core.md](app-core.md)); progress resumes after closing.
- **`GlassWindow`** — the only place that builds a window surface: `GlassWindow.configure` makes a titled window clear and dark (dark appearance, transparent full-size title bar), and a window root draws the glass with `.glassWindowBackground()`. Used by the settings, onboarding and diagnostics windows. Contract: [panel-ui-design.md](../architecture/panel-ui-design.md#glass-surface-normative).
- **`GlassSurface`** — the glass building blocks: `GlassSurfaceConfig` (tint with the `AISM_GLASS_TINT` launch override, clamped to the floor), `GlassBackdrop` (always active, always dark `NSVisualEffectView`), `GlassTintLayer` and `GlassBackground` (opaque under Reduce Transparency), plus `.glassSurface()`, which no panel view uses today.
- **`ReusableWindow`** — the shared AppKit side of the single-instance settings, onboarding and diagnostics windows: a `.managed, .moveToActiveSpace` collection behaviour, so opening never switches Spaces, and `bringToFront`. Whether a show opens fresh or brings back the open window is decided by `ReusableWindowPresence` in UIModel.
- **`ControlRecording` / `SettingsControls`** — the only interactive controls
  any surface may use. `ControlKind`, `ControlRecord` and `ControlRecorder`
  (environment key `controlRecorder`) are shared; `SettingsButton`,
  `SettingsToggle`, `SettingsPicker` and `SettingsLink` are the form-styled
  front for the settings and onboarding pages, `PanelButton`,
  `PanelIconButton` and `.recordedGesture(id:title:perform:)` the chrome
  front for the rail, the session board and the usage overview (tap gestures,
  context-menu entries and the option-click are recorded through the
  modifier with the same closure they run). Every control declares a stable
  id listed in `ControlCatalog` (UIModel) under its surface: `general.*`,
  `providers.*`, `detail.*`, `permissions.*`, `privacy.*`, `about.*`,
  `onboarding.*`, `panel.*` (header, `panel.session.<key>`,
  `panel.markSeen.<key>`, empty state, toasts, health banner), `board.*`
  (header, `board.row.<key>`, `board.open.<key>`, `board.markSeen.<key>`,
  empty state) and `usage.*`. A recorder is installed only by the inventory
  tests; the app renders the wrappers as the plain controls they replace,
  with the same closures and layout.
- **`BrandTypography`** — the single place AppKitUI builds brand text fonts. Interim: every role resolves to the system face until the font-licensing gate in [typography.md](../design/typography.md) is passed; call sites name roles, not families.
- **`SettingsView`** — resizable dark-glass window (820×600 initial, 720×480
  minimum), opened from the panel's gear (`SettingsWindowLayout.windowWidth` ×
  `.windowHeight`, `.minimumWidth` × `.minimumHeight`). A
  `NavigationSplitView` with a sidebar `List` of the `SettingsPane` pages
  (general, providers, permissions, privacy, about) and the selected page as a
  grouped `Form` with sections in the detail column (the former custom chip
  tab strip is gone), with geometry from `SettingsWindowLayout` in UIModel.
  The provider page reads the same live local integration results as
  diagnostics, including detected versions, configuration state and channels;
  its usage controls explain which providers expose verified account quota and
  which expose only session-local counters.
  Every pane is a scrollable grouped `Form` so content can never be clipped
  without a way to reach it, and the render harness
  (`VisualRenderHarnessTests`) photographs each real settings page. The
  packaged app declares German as the development region so nested SwiftPM
  string tables resolve; unit tests alone never catch a missing bundle
  language list.

## How it fits in

`runApp` is invoked by [cli-aism.md](cli-aism.md) when the binary is launched with no subcommand (or `app`). It constructs the [app-core.md](app-core.md) `AppModel` from the [server-host.md](server-host.md) `RunningServer.store`, renders [ui-model.md](ui-model.md) projections, and reads [installer-kit.md](installer-kit.md)/[server-kit.md](server-kit.md) for diagnostics.

The first-run setup settles every decision once, up front, and names where
each can be changed later. Page 1 (the Willkommen step, titled "Deine
KI-Sessions. Lokal im Blick.") decides nothing. Page 2 (Deine Tools) lists
the AI clients found locally (integration status only, no account refresh and
therefore no network, ADR-021) and asks one consent: "AISM bindet
sich in erkannte Tools ein (nur Statussignale)", default on, bound to the
existing global control (Einstellungen › Datenschutz › Einbindung in KI-Tools).
Nothing is written to any provider before that page is left. Page 3 (Funktionen)
shows Fenstersprung (Bedienungshilfen), Terminal-Tab (Automation, no live status
by design: "Frage erscheint beim ersten Sprung"), VS-Code-Fenster
(Bildschirmaufnahme, with the restart note), Beim Anmelden starten and
Signaldarstellung, then a local self-test that never blocks finishing: a failure
or a declined integration is an orange warning with "Erneut prüfen" and a link
to the settings, never a success. No setup choice enables networking or changes
the privacy boundary.

## Invariants & gotchas

- **Coherent `@MainActor` model.** The glue classes (`AppDelegate`, `StatusItemController`, `PanelController`, `DiagnosticsWindowController`) and `AppRunner.runApp` are `@MainActor`; the handful of nonisolated main-thread callbacks (signal source, `Timer`, `NotificationCenter`, `NSEvent` monitor, the Carbon callback, and the top-level `case "app"`) wrap their bodies in `MainActor.assumeIsolated` — safe because they genuinely run on the main thread. See [concurrency.md](../architecture/concurrency.md).
- **Accessory, always visible, always quittable.** No Dock icon; one fixed,
  neutral status-item glyph stays visible at every session count; the menu
  always offers Quit — otherwise a no-Dock app couldn't be closed.
- **Clean teardown.** Both termination paths run the full ServerHost barrier:
  ingestion drain, pump quiescence, store flush, then lock release. A failed
  persistence result is logged and a signal-path shutdown exits non-zero.
- **Hooks prefer the minimal helper.** Packaged hook commands point to the
  sibling `aism-relay`; `"<aism binary> relay"` remains the transition
  fallback. The app itself remains the long-running server.

## Tests

The target has focused controller-contract tests for Escape handling, both
window policies, outside-click persistence, neutral status-item rendering and
onboarding geometry. `OnboardingFitTests` renders every setup page and state at 780×640 and 720×574 in the product's full-size glass window and asserts that no form scrolls (document height ≤ viewport); `OnboardingControlInventoryTests` records every control per page, performs it and checks the effect, and scans the view source for plain controls, ad-hoc fonts and the old private palette. `PanelControlInventoryTests` and `UsageOverviewControlInventoryTests` do the same for the rail (with and without sessions, every `EmptyStateKind`, feedback and return toasts, the health banner), the board (rows, blocked rows, every empty state) and the usage overview (with and without cards) through `ControlInventoryHarness`: each rendered surface yields a sheet whose teardown fails naming every recorded control the test never performed or asserted on, and every recorded id must be in `ControlCatalog` for its surface with the catalogued kind. `SettingsRulesTests` scans every file in `Sources/AppKitUI` for plain `Button`/`Toggle`/`Picker`/`Link` outside `.alert` closures (brace-tracked, with or without `message:`), keeps a reasoned allowlist for the wrapper files, `SignalButton` and the diagnostics view, and checks every `id: "…"` literal against the catalog, so a new control without a catalog entry and an action test fails CI. Real `NSHostingView.fittingSize` checks cover every usage
provenance variant, and the render harness photographs the actual board usage
fixture. Pure UIModel tests cover adaptive horizontal sizing,
including the all-signals minimum, and edge-preserving placement. It also
relies on a warning-free build, an isolated-path app smoke and manual
Accessibility/VoiceOver QA for system integration.
