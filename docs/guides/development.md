# Development guide

For contributors: the toolchain, how to build and test, the rules that keep the architecture clean, and how this project was built.

## Toolchain

- **macOS 14+** as audit-verified compile floor (automated suite last run on
  macOS 27.0.1, real-system checks only on macOS 26; the 14.x system matrix
  is still open), Swift 5.9, Swift
  Package Manager. No external dependencies.
- **A full Xcode install is required** — the Command Line Tools alone lack XCTest, and `swift test` will fail with `no such module 'XCTest'`. After installing Xcode: `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`, then `sudo xcodebuild -license accept` and `sudo xcodebuild -runFirstLaunch`.

## Everyday commands

```bash
swift build                         # compile
swift test                          # full suite (must be green before any commit)
swift test --filter DomainCoreTests # one module's tests
swift run aism                      # launch the app (development defaults, see below)
swift build --build-tests 2>&1 | grep -c "warning:"   # must print 0
./scripts/check-current-docs.sh     # baseline, test counts, links, retired wording
./scripts/package-fingerprint.sh    # the hash the baseline pins
AISM_RENDER_DIR=/tmp/aism-render swift test --filter VisualRenderHarness  # render the views
```

Every unbundled run (`swift run`, `.build/…/aism`, the test runner) resolves to
the development environment (`AppEnvironment.resolve` in
`Sources/UIModel/AppEnvironment.swift`, paths in `EnvironmentPaths.swift`):
socket `~/.config/ai-session-monitor-dev/events.sock`, data root
`~/Library/Application Support/AISessionMonitor-Dev` with state, provider home
and `preferences.plist` under it, OTLP port 43184, Keychain service
`de.yannik.AISessionMonitor.accounts.dev`, no login item. Production values are
pinned byte-identical by `EnvironmentPathsTests`; only the packaged bundle with
the production identifier gets them, `AISM_ENVIRONMENT=production` cannot promote
an unbundled binary. `AISM_ENVIRONMENT=test` plus an absolute `AISM_TEST_ROOT`
puts everything under that root; without the root the CLI exits 2. Pointing a
development build at the real provider home is unsupported until the
provider-write guard (ENV-001 step 2) lands; sandbox every `--provider-home`
and `--settings` you pass, and run the app with `HOME` and `CFFIXED_USER_HOME`
in a temp directory, because the startup version check runs the installed
provider CLIs and they write side files into `$HOME`. The development defaults
themselves share no socket, state, provider configuration or preference domain
with the installed app.

**The bar for a commit:** `swift test` green **and** 0 warnings on a cold build (`rm -rf .build && swift build --build-tests`). Warnings are treated as failures — the codebase is warning-free and stays that way.

**Working on the window jump?** Run `./scripts/create-local-signing-identity.sh` once. Without a stable signature macOS revokes the Accessibility grant on every rebuild, so each build starts by asking for the permission again. See [packaging.md](packaging.md#bedienungshilfen-bei-entwicklungs-builds).

## Module boundaries (the rules that matter)

Dependencies point **downward only**; there are no cycles. When adding code, respect these:

- **[DomainCore](../modules/domain-core.md) imports only Foundation.** No UI, no macOS-specific, no threading. The reducer must stay a pure function.
- **LifecycleKit and CorrelationCore import only DomainCore.** Both are pure, deterministic engines (sleep/wake & process-liveness reconciliation; window-candidate scoring) with no clock of their own and no AppKit/Accessibility access, so their behavior is exhaustively unit-tested against injected inputs and fixtures. Only their glue types (`LibprocProcessProbe`, the AX adapters in AccessibilityKit) touch real system state.
- **AdapterCore imports only DomainCore and CorrelationCore.** Pure candidate-building and navigation logic (`WindowCandidateBuilder`, `NavigationPlanner`, `NavigationVerifier`); no clock, no AppKit, no Accessibility access. `WindowCandidateBuilder` is where the raw window title is read and discarded: it is never written into `WindowFingerprint` or any other output, so a grep for `.title` in that file must stay empty.
- **AccessibilityKit is the only module that imports ApplicationServices/AXUIElement.** It depends on AdapterCore and DomainCore and implements `HostWindowAdapter` for Cursor, Terminal and the experimental VS Code 1.130.x candidate. Raw window elements stay behind `AXWindowRegistry` tokens; the production path contains no private Apple symbol. Distribution is still local-signing-only until Developer ID and notarization pass.
- **[UIModel](../modules/ui-model.md) imports only DomainCore.** All UI *logic* (projections, formatting, placement geometry, hotkey parsing) lives here so it's unit-testable; it must not import AppKit. (`CGRect` comes via Foundation/CoreGraphics, which is fine.)
- **[AppCore](../modules/app-core.md) has no AppKit.** The `@MainActor` reactive bridge is testable because environment-specific values arrive as injected closures (`DiagnosticsInputs`), not direct AppKit/permission calls.
- **[AppKitUI](../modules/app-kit-ui.md) is the only target that links AppKit/SwiftUI/Carbon.** Keep it thin — push any real logic down into UIModel/AppCore where it can be tested.
- **The headless CLI paths must not *call* AppKit.** The binary links AppKitUI, but `relay`/`serve`/`status`/`install`/`uninstall` must never touch `NSApplication` (only `case "app"` does), so the relay stays fast. There's an acceptance perf test guarding this.

If you find yourself wanting to write logic inside an AppKit class, that's a signal it belongs in UIModel or AppCore instead.

## Concurrency rules

The [concurrency model](../architecture/concurrency.md) is load-bearing. In short:

- Mutable domain state lives only in the `SessionStore` actor; reads are `Sendable` snapshots.
- The UI consumes state via the store's `AsyncStream` on a single `@MainActor` `for await` loop — never a per-event `Task { @MainActor in … }` (that wouldn't preserve order).
- AppKit glue classes are `@MainActor`; nonisolated-but-main-thread callbacks (signal source, `Timer`, `NotificationCenter`, `NSEvent` monitor, Carbon, top-level `main.swift`) wrap their bodies in `MainActor.assumeIsolated` — and *only* those, because they genuinely run on the main thread.

## Testing philosophy

- **Test the logic, not the glue.** Pure modules (DomainCore, UIModel) and the reactive/host modules (SessionStoreKit, ServerHost, AppCore) are exhaustively unit-tested. AppKitUI has no unit tests — it's verified by a clean build plus a functional smoke run.
- **Tests inject clocks and persistence** so time-based behaviour (retention, staleness) is deterministic and no test touches the real disk or your real `~/.claude/settings.json`.
- **The CLI is black-box tested** by spawning the built binary and driving the real relay → serve → status flow.
- **A smoke run** (launch the app on scratch paths, feed a relayed event, check status, `SIGTERM`, confirm the socket is unlinked) covers the end-to-end app path that unit tests can't.
- **AppKit rules live in pure policies.** No test builds an `NSWindow` or an `NSPanel`, because that needs a window server and a run loop. A rule that would otherwise sit inside a window controller (which mode shows which control, which size a mode gets, what hiding does) goes into UIModel instead, where it can be pinned. `PanelPresentationPolicy` is the worked example.
- **Views take projections, not models.** A view that reaches into a live `AppModel` cannot be photographed by the render harness except through a hand-built copy of itself, which then drifts. `PanelHeaderView` and `SessionBoardView` take their inputs so the harness renders the real thing.
- **The render harness runs in CI** with `AISM_RENDER_DIR` set, and uploads its PNGs as a build artifact. It asserts nothing: a stored pixel baseline would break on every OS font change. It exists so a visual regression is visible to a human instead of invisible to everyone.

## Documentation gates

`./scripts/check-current-docs.sh` is the gate the pipeline runs before anything else. It checks that the current-status documents exist, point at the technical baseline, carry no test numbers of their own, have no dead links, and:

- **Package drift by content.** `scripts/package-fingerprint.sh` hashes every tracked file under `Sources`, `Resources`, `scripts`, `config` and `Package.swift`; the baseline pins that hash. A revision pin was tried first and could not survive a squash merge, because the branch commit it named stops existing on `main`.
- **Test count exact, skip count a ceiling.** Which env-gated cases skip depends on the machine (the CI runner has no VS Code, a dev machine does), so an exact skip number could only be green in one place. A ceiling still catches a test that quietly stops running.
- **Retired wording.** Terms describing controls that were removed (`⌥⌘P`, `Ebenen-Umschalter`, …) may not appear in the documents that describe how the product is operated today. Historical plans, specs, acceptance records and the baseline are exempt: saying what changed requires naming what went.

Removing a control means adding its name to `RETIRED_TERMS` in the same change.

## How this project is built (process)

Both merged plans followed the same disciplined loop, which is worth knowing if you pick up Plan 3:

1. **Design** — a finalized spec (`docs/superpowers/specs/`), with load-bearing assumptions verified adversarially before they're locked in.
2. **Plan** — a step-by-step implementation plan (`docs/superpowers/plans/`) that breaks the work into small, independently testable tasks with the code and tests spelled out.
3. **Implement** — task by task, test-first (write the failing test, make it pass, commit), each task followed by an independent review before the next starts.
4. **Review** — a final whole-branch review catches cross-cutting issues; then the branch is merged.

The `docs/superpowers/` folder is the durable record of that process (the "why" behind decisions). This `docs/` tree (README, architecture, modules, guides) is the human-facing explanation of the result.

## Adding to the docs

- A new module → add `docs/modules/<name>.md` following the shape of the existing ones (Why it exists · Public API · How it fits in · Invariants & gotchas · Tests) and link it from [architecture/overview.md](../architecture/overview.md) and the [README](../README.md) tree.
- A behaviour change → update the relevant module page **and** the affected architecture page (state model / concurrency / IPC) so the explanation never drifts from the code.
- Keep signatures in the docs copied from the source; accuracy over prose.
