# Panel UI design policy

> **Status:** implemented  
> **Datum:** 2026-08-07

Normative product policy for the floating panel chrome: traffic-light session
signals, two-tier signal strength, glow-breath pulse, fixed overlay level, and
hard size caps. Implementation lives in `UIModel` (`SignalPalette`,
`BeaconStyleFactory`, `HorizontalPanelLayout`, `SessionSignalState`,
`EmptyStateKind`) and `AppKitUI` (`PanelHeaderView`, `PanelController`,
`SignalButton` / `SignalLayerNSView`). Brand surfaces and typography remain
defined in `Stilbook/AI_SESSION_MONITOR_Brand_Bookmark.md`.

Related: [ui-model](../modules/ui-model.md), [app-kit-ui](../modules/app-kit-ui.md),
[state-model](state-model.md). Historical workstream:
`20-panel-design-signal-simplify.md`.
August follow-up: `21-aug-status-and-chrome-followup.md`.

## Principles

1. **Status colour codes state only.** Provider identity is never encoded in status hue (Stilbook 7.4). Labels and separate fields carry provider.
2. **Traffic-light state meanings are fixed.** Green means ready (a task is complete or a session can receive a new task); yellow means the session waits for the user; orange reports an error that needs review; red means the agent is working. Neutral is reserved for unavailable evidence, never a live state.
3. **Colour is never the only channel.** Pulse period, dash/ring pattern, activity text and VoiceOver labels remain distinct per `SessionSignalState`.
4. **Short overview, not a workspace.** The rail is not resizable: its minimum
   header sets the initial width, signals consume that complete row underneath,
   and only the first signal that no longer fits lengthens the window. Added
   width grows the middle between the leading title and trailing actions.
   Beyond twelve visible slots the rail scrolls horizontally instead of
   growing. The expanded Session Board is the one larger surface, and its size
   is fixed too.
5. **Uncertain never looks safely working.** Unknown confidence and stale lifecycle map to neutral, never green, yellow, or red.
6. **Two tiers of strength, not a ladder.** A coloured dot is a vouched live status and always burns at full strength; the neutral dot is the only reduced one, and it reduces by hue and stillness rather than by a weaker glow. Heuristic confidence renders identically to exact: at the nine-point dot the panel draws, "slightly dimmer" was not a distinction anyone could read, it only made the rail look uneven. The safety net is the state override, not the styling.
7. **The pulse is a glow breath.** The halo is a composited radial gradient whose opacity brightens and dims in the state's rhythm; the dot itself never changes size. No rasterized shadow scale (that produced a square shimmer around the pulse).
8. **Always overlay.** The panel floats above other windows; there is no user-facing layer toggle and no second hotkey for level. `PanelLayerMode` remains an internal mapping for the controller and tests.

## Panel modes

The panel has four in-place presentation modes. The panel never opens a
second window for any of them.

| Mode | Surface |
|---|---|
| `compact` | The signal rail |
| `board` | The expanded session board |
| `usage` | The account usage overview |

## Header (no brand mark)

The header starts with the title. There is **no** decorative brand icon in the
panel chrome: at 14 pt the static mark read as an unexplained control and
contributed nothing the title did not already say. The product mark remains
the menu-bar status item and the Stilbook assets; it is not a header control.

| Item | Value |
|---|---|
| Leading content | Compact title (at least "AISM") |
| Trailing controls | Expand/collapse (board mode), usage entry (compact only, only while its preference is on), settings gear, close (X) |
| Not present | Brand image, layer toggle, free resize handles |

In compact and board modes, the title remains at the leading edge while
the complete expand-or-collapse/settings/close group is anchored to the
trailing edge. Only the space between title and action group is flexible;
spacing within the group stays 8 pt. When additional sessions lengthen the
compact rail, no action drifts with the signal count: all added width becomes
middle space.

Do not use `Stilbook/AISM-Monitor.png` as the app mark; that asset is a
layout/chrome mock of monochrome dots, not the product brand icon. The
Stilbook source `Stilbook/AISM-Icon.png` remains the brand reference for the
status item and packaging, not for the panel header. Typography follows the
normative [Athelas + Vanguard standard](../design/typography.md); the current
system-font UI is the documented interim state until the licensed font files
pass the embedding gate.

## Session signal colours (panel dots)

### Buckets

| Bucket | Role | Hex (dark panel) | Meaning |
|---|---|---|---|
| **ready** | Green | `#00FF7A` | Task complete or session ready for a new task |
| **attention** | Yellow / orange | `#FFE600` input; `#FF9500` error | User action needed: yellow waits for the user, orange reports failure |
| **busy** | Red | `#FF5261` | Agent is currently executing work |
| **inactive** | Violet | `#A78BFA` | Finished and untouched past `finishedInactiveAfter` |
| **background** | Signal blue | `#0A84FF` | Main turn finished, sub-agents still appending (`backgroundActiveWindow`) |
| **neutral** | Graphite | `#8A8F94` | Evidence is uncertain or stale |

Light menu-bar surfaces use darker bases so each clears contrast on near-white: ready `#008C42`, input `#9A7000`, error `#B25000`, busy `#C41020`, inactive `#6D28D9`, background `#0064D8`, neutral `#4A4C4E`. Dark-panel hexes above are the product anchors for tests and harness checks (`SignalPalette.darkSurface`).

### Mapping: `SessionSignalState` → bucket

| `SessionSignalState` | Bucket | Notes |
|---|---|---|
| `working` | **busy** (red) | Session is executing work |
| `needsInput` | **attention** (yellow) | Waiting on the user |
| `finished` | **ready** (green) | Task completed; a new task can be sent |
| `error` | **attention** (orange) | Failure / fault requires review; orange prevents it from reading like an input request, and it is never red |
| `idle` | **ready** (green) | Session can receive a new task |
| `uncertain` | **neutral** (graphite) | Graphite and never pulsing; includes stale and unknown-confidence paths |
| `inactive` | **inactive** (violet) | Derived from age, never stored; label "inaktiv"; never pulsing; counted in the menu bar under its own role, ranked last |
| `backgroundActive` | **background** (signal blue) | Derived from sub-agent file freshness, never stored; label "Hintergrundarbeit"; pulses at 2.4 s and reaches a full halo while remaining slower than working; counted in the menu bar right after working ([ADR-018](adr-018-background-activity-signal.md)) |

### Rules

- Internal enum cases (`SessionSignalState`, `SignalRole`) **remain** six (or more) for accessibility rhythm, dash rings and tests. The colour map collapses related roles into ready, attention, busy, inactive, or neutral.
- **Why `inactive` earned a bucket instead of a collapse.** The board tints its legend lines and the ratio bar by bucket. Folding inactive into `ready` would erase the distinction on the two surfaces built to show the mix at a glance; folding it into `neutral` would dress a vouched state in the grey that means "no usable evidence". It is the one bucket added since the traffic light was fixed, and it is a status meaning, not a fifth strength tier.
- `finished` stays green whether it was seen or not. Attention is an internal acknowledgement signal and is not shown in the hover card.
- Session limits and interruptions project as `needsInput` and are therefore yellow, never green. Errors retain the attention bucket for ordering/counting but use their own orange signal.
- Confidence never dims a coloured dot: heuristic renders identically to exact. Unknown confidence forces `uncertain` → neutral, and the hard floor lives one step earlier in `PanelViewModel.signalState` (stale or unknown lifecycle → `uncertain`), where styling cannot weaken it.
- **Provider never via status colour.** Separate chrome or labels may show provider; dots do not.
- **Why `background` earned a bucket too.** It means "work is running", but folding it into `busy` would count delegated background work as a blocked main turn on the same two mix surfaces; the point of the state is that the user COULD type while it runs.
- Resting finished rows (presentation only; see [session-end-detection](session-end-detection.md)) keep the ready hue and rank lower; past `finishedInactiveAfter` they turn violet and read "inaktiv". At `finishedHideAfter` they leave the panel unless fresh background activity proves work is still continuing. Seen and unseen finishes use the same clocks.

### Conflict with Stilbook 7.3

Stilbook section 7.3 defines a **six-colour** status system (Running = yellow `#FFD84D`, Needs Input = orange, Completed = green, Error = red, Limit = purple, Idle = grey).

For **panel session dots only**, this policy **replaces** that mapping with the traffic-light three above:

- Running / working is **red**.
- Finished and ready are **green**.
- Input, questions, limits and interruptions are **yellow**; failures are **orange** while retaining the attention bucket.
- Uncertain evidence is neutral graphite.
- Violet `#A78BFA`, which Stilbook 7.3 reserved for "Limit erreicht", now carries the status "inaktiv". Limits project as `needsInput` and render yellow, so the reserved hue had never shipped for them ([ADR-017](adr-017-inactive-presentation-state.md)).

Brand yellow may still appear as chrome accent or non-dot UI. The six-colour system may still guide other surfaces if product later reuses it; panel dots stay on the buckets above until this document is revised.

## Signal symbols and motion

The opt-in symbol presentation (`SignalPresentation.symbol`) replaces the
glowing dot with an SF Symbol that carries the state in shape, colour and
motion. The dot remains the default; the symbol is an alternative the user
selects in settings. Colour is never the only channel: each symbol also has a
distinct shape and its own motion pattern, so the states remain readable
without hue.

### State mapping

| `SessionSignalState` | SF Symbol | Motion | Colour bucket |
|---|---|---|---|
| `working` | `arrow.triangle.2.circlepath` | spin 1.6 s | busy (red) |
| `needsInput` | `hand.raised.fill` | bounce, 0.9 s pause | attention (yellow) |
| `error` | `exclamationmark.triangle.fill` | wiggle, 0.6 s pause | attention (orange) |
| `finished` | `checkmark.circle.fill` | settle (one bounce, then still) | ready (green) |
| `idle` | `checkmark.circle` | none | ready (green) |
| `inactive` | `moon.zzz.fill` | none | inactive (violet) |
| `backgroundActive` | `gearshape.fill` | spin 3.2 s | background (signal blue) |
| `uncertain` | `questionmark.circle` | none | neutral (graphite) |

When confidence is `unknown`, the symbol is forced to the `uncertain` state
regardless of the last known activity, same rule as the dot (STATE-001).

Motion kinds:

- **spin** (`1.6 s` working, `3.2 s` background): continuous rotation, one full turn per period. Implemented as a plain `rotationEffect` with linear repeat; resets on disappear so the next appearance restarts cleanly.
- **bounce** (`0.9 s` pause, needsInput): repeating SF Symbol bounce via `.symbolEffect(.bounce)`.
- **wiggle** (`0.6 s` pause, error): repeating SF Symbol wiggle via `.symbolEffect(.wiggle)`.
- **settle** (finished): one bounce when the symbol appears, then still. A fresh result is announced once and does not keep asking for attention.
- **none** (idle, inactive, uncertain): static. The grey uncertain symbol never animates because motion would claim a liveness the evidence does not support.

`finished` and `idle` share the `checkmark.circle` shape because both mean "ready". The filled variant (`checkmark.circle.fill`) marks a fresh, unseen result; the outline marks one that has been resting.

### macOS 14 fallback

The deployment target is macOS 14, where rotation (as a `symbolEffect`), wiggle
and indefinite (periodic) bounce do not exist. Spin is a plain
`rotationEffect` and works everywhere. On macOS 14, bounce and wiggle both
fall back to `symbolEffect(.pulse)` with `.repeating`. The settle effect uses
a value-based `symbolEffect(.bounce, value:)` trigger and is available on all
supported systems.

### Reduce Motion

When the system's Reduce Motion setting is active, `SignalSymbolFactory.spec()`
passes `.none` as the motion for every state. The symbol's shape and colour
still carry the state meaning, exactly as the dot presentation relies on shape
and text when its pulse is suppressed.

## Sizes

Concrete product constants (lock in code and tests; names from `HorizontalPanelLayout`):

```text
overviewMaxWidth          = 560   // soft auto-fit cap
overviewMaxVisibleSlots   = 12
absoluteMinimumWidth      = 154   // full-title header floor
headerMinimumWidth        = 154   // full title + controls + uniform gaps
idleStateWidth            = 154   // "Keine Sessions" in the rail: the header floor
emptyStateCardWidth       = 270   // problem card: title + two-line detail
emptyStateCardHeight      = headerHeight + 72  // title + wrapped detail (+ action)
// Panel is not free-resizable: width follows content, height is fixed chrome.
```

### Height

The rail is fixed chrome height. The user cannot make the panel taller or shorter than the layout needs for the current content mode.

| Mode | min height | max height |
|---|---|---|
| Populated | `HorizontalPanelLayout.height` (header + chip + padding; e.g. 24+22+6 = 52) | same (fixed) |
| Empty, title-only (`noSessions`) | `HorizontalPanelLayout.height` (52, the populated rail) | same (fixed) |
| Empty, problem card | `HorizontalPanelLayout.emptyStateCardHeight` (header + 72) | same (fixed) |

Overall **max height** for the panel window is `emptyStateCardHeight` (tallest chrome we ship). No vertical inflation for empty space.

### Width

| Constraint | Rule |
|---|---|
| Header minimum | full title + expand + settings + close with uniform 8 pt gaps; `AISM` is only the narrow-screen fallback |
| Content minimum | At least **one** signal slot when sessions exist; never shrink so signals clip out of the chrome floor |
| `min width` | 154 pt full-header floor, capped by available screen width; five 22 pt signal slots fit below it |
| Auto-fit width | Stays at the header floor through five signals; the sixth and each following signal lengthen the middle between title and trailing actions by one slot, up to `min(overviewMaxWidth, available screen width)` and `overviewMaxVisibleSlots` |
| Free resize | **None.** Size follows session count and presentation mode; with zero sessions the empty-state kind also picks the box (154 × 52 rail or 270 × 96 card) |
| Beyond 12 sessions | Horizontal scroll **inside** the rail; auto-fit width stays ≤ 560 |

`HorizontalPanelLayout.emptyStateSize(for:)` picks one of two boxes by what the
state has to say (`EmptyStateKind.isTitleOnly`: no detail line, no action):

- **Title-only (`noSessions`, and `nil`, which the panel draws as
  `noSessions`):** the populated rail's box, **154 × 52**, the same size as the
  rail with one session. The view draws no card: the beacon sits in the first
  22 pt signal slot and "Keine Sessions" beside it in the chip row.
- **Every other state (a problem or the recovery notice):** the card,
  **270 × (header + 72) = 270 × 96**. Detail copy can wrap to two lines and an
  action button can sit beneath it.

With no sessions, a change between the two kinds of state resizes the panel:
`PanelController` watches the session count and the empty state, and resizes
once per model update: either change only marks the geometry dirty, and the
resize runs on the next main-queue turn from the settled values (AppModel
publishes `rows` before it recomputes `emptyState`, so reacting to each would
detour through the rail on the way to the card). With sessions the empty state
does not affect the size, so health copy never moves a populated rail. Both
boxes stay soft-capped by
`overviewMaxWidth` and the available screen width.

The chrome around the card's text column costs `2×horizontalPadding +
2×cardPadding + 2×emptyStateBeaconDiameter + emptyStateContentSpacing`. The
beacon counts **twice** its diameter because `SignalButton` frames the dot at
`diameter * 2` for its halo; modelling it once left the longest title 0.6 pt of
room while the fit test reported ten. The in-rail title costs
`2×horizontalPadding + slotWidth + slotSpacing` beside it, and
`EmptyStateFitTests` demands 8 pt of headroom on top so a font change fails a
test instead of ellipsizing.

### Empty-state presentation

| Kind | Beacon | Meaning |
|---|---|---|
| Setup / health problems | **neutral** (never ready green) | Hooks missing, store unusable, tracker blind |
| `noSessions` | **neutral** too (an empty list is not a finished session) | Truly nothing tracked; drawn in the rail, title "Keine Sessions" |

Broken setup always outranks `noSessions`. There is no "everything is done"
state: a finished session stays on the rail as "inaktiv" instead of being
hidden behind a card, so an empty list means the list is genuinely empty.

### Minimum visible chrome (normative)

At minimum width the user still sees:

1. Name (at least “AISM”)  
2. Expand control (collapse in board mode; never both)  
3. Settings control  
4. Close (X)  
5. At least one session signal (when any session is open)

Minimum height equals the full header + rail (or empty chrome) so nothing clips.

### Status and feedback accessories (normative)

Populated health warnings, failed-navigation remedies and the temporary
return-to-origin action live in a separate borderless, non-activating child
panel. They never participate in principal sizing: for a fixed session count,
changing any of these states leaves the principal frame unchanged.

The accessory trails the principal panel, prefers the space below it, clamps
to the visible screen and flips above at the lower screen edge. Only one is
shown at once, in priority order: navigation feedback, return-to-origin,
health. This keeps the session rail stable without sacrificing readable copy or
action targets.

### Session Board (normative)

The rail expands **in place** into a fixed 760×440 board and collapses back. It
is the same panel and the same overlay level, never a second window.

| Item | Value |
|---|---|
| Size | 760×440, min = max, not user-resizable |
| Sidebar | 190 pt: one legend line per `SessionSignalState` with its count, including the full `Hintergrundarbeit` label, then the session total and a status-family ratio bar |
| Table | Status (118 pt so `Hintergrundarbeit` stays visible), Session (at least 180 pt, with provider · activity beneath), Fenster, Zeit, „Öffnen“ |
| Hover usage | No usage strip in the board. The compact rail's session hover card adds a hairline-separated „NUTZUNG“ section below the metadata table. Fresh provider-reported subscription windows show remaining percent and a neutral progress bar; API sessions show exact session tokens; no prices. Account-wide quota and session-local counters are explicitly labelled. Derived display data is in memory only and cleared on restart. |
| Colour | The same ready / attention / busy / neutral families as the rail |
| Strength | Same two-tier rule as the rail (board dots forward contrast and differentiate-without-colour) |
| Row action | Row click and „Öffnen“ both call `navigate`; ordinary rows stay enabled, while a structurally unbindable subagent aggregate disables the jump |
| Hover cards | On the rail only, with session metadata and the optional usage section. Board mode has no hover cards. |
| After hide | Always reopens compact |

„Öffnen“ is not disabled merely because a resolution may be five seconds old:
the jump itself can say what stopped it and offer the remedy. It is disabled
only when a structurally derived subagent aggregate has no retained member
binding that could safely identify a navigation target.

## Hover card (`SessionInfoView`)

Rail-only detail under the pointer. Headline blocks (2026-09-05):

```text
<project last path component>                    ← the title; no "PROJEKT" label
<optional chat / thread title, one line, ≤ 48 chars, middle-cut>  ← only when known
STATUS  <activity>  seit <duration>
— metadata (KI, Sitzung, Fenster, optional Terminal)
— NUTZUNG · <provider>-Konto: one row per reported window, "x % übrig", bar, reset
           or NUTZUNG · diese Session: Tokens "n in · m out" with its scope
```

- **Chat title** is not a free-text prompt. It is an allowlisted, sanitized
  provider field projected as a `SessionDetail` line labeled `Chat` (see
  [session-display-label.md](session-display-label.md)). Missing title → omit
  the secondary line entirely (no UUID, no “—”). When present it is **one
  line in a uniform size**: the projector caps it at
  `PanelViewModel.chatTitleCharacterCap` (48) with a middle cut, the view
  truncates anything still too wide in the middle. The sanitizer owns the
  accepted value; the cap only keeps the line short.
- The `PROJEKT` label is gone: the project name is the card's title. The
  nested working directory (`Arbeitsverzeichnis`) is not a card line; the
  project already identifies the session. `Sitzung` shows the session age.
- Usage has no prices. Subscription accounts get one row per window the
  provider reports (Claude: five hours and seven days through the status-line
  bridge; Codex: whatever its rollouts carry), each with the remaining
  percent, a neutral bar and the reported reset. Everything else shows the
  session's input/output tokens with their scope. No provenance lines.
- **Width and anchor (2026-10-02).** The card is a fixed 230 pt wide (288 pt until 2026-10-09)
  (`HorizontalPanelLayout.hoverCardWidth`), whatever the rail looks like: it
  shows one session, so the number of dots must not decide its width (a
  one-dot rail is 154 pt, twelve dots 328 pt). It is centred horizontally on
  the dot under the pointer (the tracking view's live screen frame, read at
  every presentation) and kept 8 pt inside the visible frame of the display
  that owns the rail; on a screen narrower than 246 pt it shrinks to the
  visible width minus 16 pt. Without a dot it starts at the rail's left edge.
  The pure geometry is `SessionInfoPlacement.cardWidth` and `frame(...,
  anchorX:)`, covered by `HoverCardGeometryTests`.
- The card normally hangs 8 pt below the rail and flips above when it fits
  there completely. If neither side fits, it retains the below-rail edge while
  a bounded viewport contains the full-height scrollable document. Headline,
  metadata and usage scroll together; no fixed headline is promised. The
  viewport stays on the selected display, and the card follows live rail moves
  and resizes. Mouse entry retains ownership across the hide grace; refresh
  preserves same-session scroll position. This is the automated RF-03
  implementation, with real keyboard/VoiceOver and installed-app checks open.
- Short status labels keep `<activity>  seit <duration>` on one line. At the
  fixed card width, a long label such as `Hintergrundarbeit` moves the
  duration below the unbroken status word.
- `Chat` is excluded from the metadata grid so it is not duplicated under PROJEKT.
- Attention state is never shown in the hover card.
- Navigation and pending-return accessories sit outside the 52 pt rail. While
  either is visible, the hover **card** is suppressed to avoid two competing
  secondary panels
  (`PanelHoverPolicy.hoverBlockedByChromeOverlay`); it may reappear when the
  accessory ends if the pointer is still on the chip.

## Glass surface (normative)

The settings, onboarding and diagnostics windows are dark glass. The panel
family (rail, board, usage overview, hover card, toasts, health banner) keeps
its own matte near-black (`surfaceVoid` `#050505`): a glass prototype of the
rail read grey and soft next to it, and the operator kept the old panel on
2026-10-03. `.glassSurface()` exists for a later panel iteration and is not
used by any panel view today. `GlassWindow.swift` is the only place that
builds a window surface; a window root asks for `.glassWindowBackground()`.

- Material: an `NSVisualEffectView` with `.hudWindow`, `.behindWindow`, state
  always active and dark appearance (`GlassBackdrop`). An inactive material
  would turn flat grey, because a non-activating panel never becomes the active
  window. The black tint lies over it.
- Tint floor 0.80, standard 0.85, base `#08090B` (`GlassTint`). The floor is
  the smallest tint at which every signal colour keeps 3:1 over a pure white
  backdrop; `GlassTintTests` enforces it, together with 4.5:1 for secondary
  text at the standard tint.
- `AISM_GLASS_TINT` overrides the tint at launch for a design check. The value
  is clamped to the floor.
- Radii (`GlassRadius`): 6 control, 10 card, 14 floating surface. Titled
  windows keep the system window corner. The panel keeps its existing radii.
- The settings, onboarding and diagnostics windows left the system appearance
  on 2026-10-03 (operator decision). `GlassWindow.configure` sets the dark
  appearance on the window, and `glassWindowBackground()` also forces dark
  content with `.environment(\.colorScheme, .dark)` and tints native controls
  with the window green.
- Chrome stays monochrome: the settings sidebar tiles are white at 12 % and the
  onboarding fact icons are white. These windows use system green `#30D158`
  (`BrandAccent.affirmative`, operator decision 2026-10-06) for the primary
  action (`GlassProminentButtonStyle`, dark label), the control tint, the
  onboarding progress, the hotkey recording highlight and the granted marks.
  It is deliberately not the status green `#00FF7A`. The panel keeps brand
  yellow `#FFD84D` (`PanelPalette.accent`). The settings sidebar selection
  stays native; no custom selection drawing.
- Reduce Transparency renders the base colour opaque. Increased Contrast
  replaces the lit edge with an even 0.34 line.

## Accessibility

- Pulse periods and dash/ring patterns stay **per-state** distinguishable without relying on hue.
- Activity text and full VoiceOver labels remain required alongside colour.
- Hover project header combines project name and chat title when present.
- Reduced Motion: stop or simplify pulse; stop all symbol motion (every spec receives `.none`). States remain readable via shape/text/colour in both presentations.
- Reduced Transparency / increased contrast: dedicated rendering paths in AppKitUI; the same status meanings still apply.

## Ownership

| Concern | Module |
|---|---|
| Bucket colour map, layout constants, signal state roles, empty-state kinds | `UIModel` |
| Header composition (title + controls), `NSPanel` fixed size, horizontal scroll, radial glow layers | `AppKitUI` |
| Brand mark source (status item / packaging, not panel header) | `Stilbook/AISM-Icon.png` |

Change this document before changing product constants or the three-bucket mapping.
