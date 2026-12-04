# AccessibilityKit

AccessibilityKit is the only module that imports ApplicationServices and owns raw `AXUIElement` references. It implements Cursor and Terminal enumeration plus an experimental VS Code 1.130.x candidate with public Accessibility APIs. It also owns the host-specific exact actuation channels, including the permission-free editor CLI. There is no application-only fallback channel. The candidate is not release-approved until its real matrix passes.

`AXWindowRegistry` retains live window elements behind opaque, process-local `WindowToken` values. Electron candidates additionally bind the stable WindowServer window number to that token, so two equal titles remain different windows and a later focused AX element can be reconciled with the same target identity. Raw titles remain volatile inside this registry only. Tokens from another process cannot alias. Missing or ambiguous entries fail safely. The registry is cleared on trust revocation and app shutdown, and host-scoped entries are removed when a host disappears.

`AXClient` enumerates windows, records redacted facts, raises a registry-resolved element and verifies the currently focused element by token. Neither a raw window title nor an AX reference crosses the AdapterCore boundary. Static CI rejects `_AXUIElementGetWindow` and `@_silgen_name` in production sources.

Electron hosts do not always expose the same document-window set through AX
and WindowServer. Permission-free WindowServer inventories are therefore
collected on every pass; AX inventories supplement them only when trust exists.
Duplicate windows remain distinct. Workspace parsing accepts the observed
bare workspace title, `file — workspace` and
`file — workspace — Visual Studio Code` forms; a path-looking value remains a
workspace-boundary input rather than a project-name shortcut. Raw titles are
used transiently inside AccessibilityKit only.

An explicit session click requests one fresh resolution pass for cached
ambiguous, unbound, stale or incomplete results. It does not lower scoring,
freshness or lead thresholds. Indistinguishable windows remain ambiguous and
are never handed to AX/AppleScript.

Navigation channels are independently permissioned. Exact editor CLI
navigation is permitted only when a fresh, unique resolution proved that exact
workspace/window through a workspace root, current working directory, or
window-locator match; a basename, process ancestry or same-named worktree
never authorises `--reuse-window`. After a successful `--reuse-window` the
channel also activates the host process: the CLI focuses a window inside the
editor but does not always steal frontmost from another app (measured as
`wrongAppInFront`). Opening a missing project with `--new-window` is a separate,
explicit second action. All VS Code-family hosts use the exact entry in the
public Accessibility Window menu as their permission-backed fallback. The
capability diagnostics deliberately do not claim direct `kAXRaiseAction` for
that family; raw-raise measurements remain diagnostic evidence only.

WindowServer IDs and owner PIDs are visible without a capture grant, but macOS
may omit foreign window titles. Since those titles carry the Electron project
name, a refused VS-Code-family click checks Screen Recording only after the
free fresh resolve failed. It requests the standard system grant from that
explicit click, retries once after success, and otherwise offers the matching
System Settings pane plus retry. Accessibility remains necessary for the exact
Window-menu fallback; Terminal tab selection additionally needs Automation.
The Terminal path accepts a TTY only while its session is confirmed live,
selects no target by title or workspace text, and earns `seen` only after a
separate read-only AppleScript query proves that Terminal is frontmost and its
selected tab still has that exact TTY. Action and verification share a 900 ms
monotonic budget; cancelling the actuation terminates a running `osascript`
process.

For sessions hosted by an editor extension, a PID/start-time-checked live
process chain confirms only that the session is still live. It is never a
substitute for unique, direct workspace/window correlation. Without that
proof, a refused or ambiguous result stays refused and no host application is
brought forward.

All blocking Process, AppleScript and AX work runs outside MainActor through a
cancellable `NavigationActuation`. A newer click cancels the old channel's
process; an actuation that cannot verify its exact window or selected TTY never
marks a session seen.
