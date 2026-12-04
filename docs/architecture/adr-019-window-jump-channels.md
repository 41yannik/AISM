# ADR-019 — Window-jump channels instead of a single mechanism

**Status:** accepted for the technical pre-RC
**Date:** 2026-08-13 (decision first implemented 2026-08-07)
**Scope:** Session-to-window navigation, ambiguity and permission handling
**Renumbered:** 2026-08-18, from ADR-017. Two files had claimed 017 since
2026-08-15; [ADR-017](adr-017-inactive-presentation-state.md) keeps the number
because the ADR chain itself refers to it ([ADR-016](adr-016-session-end-detection-policy.md)
records it as its amendment, [ADR-018](adr-018-background-activity-signal.md)
cites it) and because ten further references, including the brand book and two
source comments, resolve to it. Older documents may still cite this decision as
ADR-017.

## Context

A single Accessibility-based raise fails for the VS Code family
(`kAXRaiseAction` measured 0/4) while Terminal's AX path works, and some hosts
offer a permission-free editor CLI. Forcing one mechanism either breaks a host
or demands permissions the user has not granted.

## Decision

1. Navigation is a channel abstraction, chosen per host: Accessibility,
   Editor-CLI (`--reuse-window` for the VS Code family), AppleScript TTY
   targeting for Terminal tab precision, and permission-free WindowServer
   correlation.
2. Fail-closed ordering: application-only activation is never a fallback for
   an ambiguous, stale, unbound or wrong-window result. Screen recording is
   requested only after permission-free resolution has failed. A confirmed-live
   Apple Terminal TTY may be recovered only when the selected TTY is read back
   exactly after actuation.
3. Already-here is a first-class outcome: a click on an already-focused target
   pulses "Bereits in diesem Fenster" and marks seen without repeating a
   channel; information toasts auto-dismiss without remedy buttons.
4. Ambiguity never goes to AX or title/workspace-based AppleScript. The only
   narrow exception is a confirmed-live Apple Terminal session with a plausible
   TTY: Terminal resolves the structured TTY itself, then a separate read-only
   selected-tab query must verify it. Ambiguous, stale or incomplete evidence
   otherwise remains refused and moves no foreign application.
5. Navigation is conservative and verified: `markSeen` happens only after a
   verified window hit, and a verified jump offers the way back; a failed or
   refused jump offers none.
6. Editor-CLI success (exit 0) does not by itself prove the target changed;
   the verified AX menu path remains the confirmed Editor fallback. Terminal
   tab accuracy needs Automation.

## Consequences

- The editor CLI stays permission-free; the reliable AX editor fallback needs
  Accessibility, and foreign WindowServer titles may need Screen Recording.
- A later Mac App Store variant would have to re-prove this scope separately;
   direct distribution keeps the full range.

## Revisit

Revisit the channel matrix in R4 (real AX/navigation acceptance), including
tmux, kitty, WezTerm and iTerm2 which are carried by the abstraction but not
installed on the reference machine.
