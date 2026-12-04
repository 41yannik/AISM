# R4 navigation-harness preflight — 2026-08-16

This is an opt-in source-test harness record, not a signed-bundle panel E2E
acceptance and not a closure of a manual matrix row. It contains no paths,
window titles, tokens, PIDs, session IDs or application content.

## Scope and safety controls

- Command gate: `AISM_NAV_LAB=1` plus one explicit `AISM_NAV_HOST` value.
- Terminal commands receive a run-unique tab title; cleanup closes that tab,
  never its containing window.
- Editor windows are identified and closed only by a run-unique owned-folder
  marker. Tests never target a pre-existing editor window.
- Normal output is limited to host ID, owned-window count, route result,
  verified/attempted count, failure class and skip reason.

## Executed source-harness evidence

| Host | Preflight | Result | Interpretation |
|---|---|---|---|
| Terminal | owned-tab cleanup and multi-window raw-raise comparison | owned-window guard passed; `raiseOnly` 4/4, `raiseAndFocus` 4/4 | evidence for the harness-owned terminal channel only |
| Terminal | immediate repeat | AX did not publish the owned window within the bounded poll; environmental skip | correctly neither a pass nor a product failure |
| VS Code 1.133.0 | same-basename collision, latest run | two owned windows; production resolver returned `ambiguous`; exact channels invoked: 0 | real facts were frozen into `WindowResolutionService`; no direct workspace proof was exposed |
| VS Code | direct channel lab | Editor CLI accepted 2/2; public Window-menu actuation accepted 0/2 | CLI was verifiable in this run; Window-menu route remains unverified |
| VS Code | direct CLI → token binding → verifier | 2/2 verified | channel-lab evidence only; no AISM panel, outcome log or Seen projection was used |

Cursor was not available for a host run. The Antigravity host selection was
executed and explicitly environment-skipped because it was not installed and
running. The system-surface conditions (second display, Spaces, Fullscreen,
Stage Manager and TCC revoke/regrant) were not run.

## Panel E2E runner status

`NavigationPanelE2EAcceptanceTests` now provides an opt-in frozen-bundle
slice. It verifies the bundle signature, launches only an isolated app
process, relays from an owned Terminal tab, presses the actual status item and
panel row through AX, and checks the exact frontmost token, content-free
`NavigationOutcomeLog`, and persisted Seen state. A second slice verifies that
an ambiguous same-name setup remains non-actionable and unseen.

The signed `dist` bundle available during this update passed signature
verification, but both E2E cases were **environment-skipped** because an
already-running AISessionMonitor process owned the same bundle identifier. The
runner intentionally refuses to terminate a process it did not start. This is
not E2E evidence and does not close a matrix row.

## Consequence

The harness now distinguishes the selected host and records setup shortfalls
without silently choosing the first editor. The P0 same-basename guard has
live-owned-window resolver preflight evidence. The required signed-bundle
panel E2E and the 21-case product matrix remain open. No capability prefix
changed.
