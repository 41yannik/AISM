# AISessionMonitor — Documentation

AISessionMonitor is a **macOS menu-bar tool that shows, at a glance, the status of every AI coding session running on your machine** — which assistant is working, which one is waiting for your input or approval, which finished and is ready for a new task, and which is in an uncertain or stale state. It never stores or logs your prompts or the assistant's answers.

> **New here? Read this page, then [architecture/overview.md](architecture/overview.md).** Those two give you the whole mental model in ~10 minutes.

## What problem it solves

When you run several AI coding assistants in parallel (across terminals, VS Code, Cursor, Conductor, …), you constantly tab between windows just to check "is it done? does it need me?". AISessionMonitor answers that from the menu bar so you never have to poll windows manually. Its guiding rule is **correctness over coverage**: an uncertain or out-of-date state is *never* shown as a confident "working" — if the tool isn't sure, it says so.

## The one-paragraph mental model

Local AI agent clients fire lifecycle hooks, local OTLP records or controlled
Runtime-/ACP events. Strict allowlist boundaries reduce them to content-free
sensor evidence. A pure reducer stores one ledger entry per sensor; the
deterministic FusionEngine selects one explainable status or an explicit
conflict/unknown result. Claude, Codex, Gemini, Kimi, Grok and Qwen have
ownership-safe automatic setup; other providers retain the documented shared adapter
boundary. See [architecture/overview.md](architecture/overview.md).

## Current status

The September 5 finding dossier
separates confirmed defects, passing controls and unexecuted go-live gates.
Its strict acceptance mode remains red even when known-defect characterization
passes. It includes a dedicated analysis and tests for each readiness finding.

| Phase | Scope | Status |
|---|---|---|
| Plan 1/2 + Phase A/B/C | Core, App, Correctness, Product Shell, State V5 with ordered evidence ledgers, Lifecycle, Correlation | implemented |
| Phase D | Cursor-/Terminal-Accessibility, experimenteller VS-Code-1.130-Kandidat und verifizierte Navigation | implementation merged; real-host matrix open |
| Optimierungslauf | targeted correctness, security, persistence, installer, and UI fixes | abgeschlossen; Clean-Gesamtgate grün |
| Phase E | public AX path, worker, product/privacy polish, release readiness | E0–E4 technisch umgesetzt; E5–E8 teilweise/extern blockiert |
| Funktionsvollendung | Multi-Provider-Vertrag, Identität, Bedienung und Recovery | technische Slices umgesetzt; reale Provider-/AX-/Systemmatrix offen |
| Session Board | ausklappbare 760×440-Übersicht im selben Panel, Panel-Vereinfachung (kein freies Resize, keine Ebenenwahl) | umgesetzt und automatisiert belegt; Renderartefakte vorhanden, reale Bedienabnahme offen |
| Aug-Follow-up (Status, Sources, Chrome) | Grok/Kimi/Codex sources, Freigabe-Signale, rest/hide, Panel/Settings-Chrome | Code und Tests in der [Baseline](release/current-technical-baseline.md); Doku-Sync im internen Archiv (Codex 21) |
| Hover-Chat + Fenstersprung (2026-08-07) | Session display labels; best-effort / already-here navigation | [session-display-label](architecture/session-display-label.md), interner Abschlussbericht (Codex 22) und Window-Jump-Härtungsplan (2026-08-07) |
| Codex-Tracking-Härtung (2026-08-09) | native Hooks, aktueller App-Server-Vertrag, begrenzte Open-Rollout-Recovery, kanalgenaue Diagnose | automatisiert umgesetzt; [ADR-011](architecture/adr-011-codex-tracking-channels.md); 100 reale Läufe und 7 Shadow-Tage offen |
| Coverage gaps (2026-10-01) | MiMo Code via the OpenCode family; background shell commands as background work (Claude Code; Grok planned); Codex hook events corrected; editor extension sessions and weekly provider radar (planned) | [provider integrations](guides/provider-integrations.md), [ADR-022](architecture/adr-022-background-shell-commands.md), [provider radar](guides/provider-radar.md) |

The full roadmap, including what was deliberately deferred, is in [roadmap.md](roadmap.md). Panel chrome policy: [architecture/panel-ui-design.md](architecture/panel-ui-design.md).

The one current set of revision, build, test, package and render measurements is
the [technical baseline](release/current-technical-baseline.md). Historical
acceptance records retain their original figures. The real provider-/AX-/system
matrix remains a separate release gate; its current, non-historical routing
status is [R4–R6 acceptance status](release/r4-r6-status-2026-08-16.md).

## How this documentation is organised

```
docs/
├── README.md            ← you are here: what it is, the mental model, the map
├── roadmap.md           ← current phase status, release blockers, and next steps
├── improvement-and-mvp-plan.md
│                         audit findings, target architecture, hardening + MVP plan
├── architecture/        ← the "how it works" cross-cutting explanations
│   ├── overview.md          big picture: module map, dependency graph, data flow
│   ├── adr-011-codex-tracking-channels.md  Codex channel authority and rollout gate
│   ├── adr-020-session-usage-channel.md    in-memory hover usage, not session truth
│   ├── adr-023-session-content-and-follow-up-prompt.md  local follow-up prompt (accepted, not built)
│   ├── state-model.md       the session state model + the pure reducer + invariants
│   ├── panel-ui-design.md   panel chrome, signals, sizes (normative)
│   ├── session-end-detection.md  hide vs end clocks, finished rest/hide
│   ├── concurrency.md       the actor + AsyncStream + @MainActor threading model
│   └── ipc-and-privacy.md   relay → socket → receiver, redaction, security, lifecycle
├── modules/             ← one reference page per code module (its public API + role)
│   ├── domain-core.md · hook-contract.md · persistence.md · session-store-kit.md
│   ├── server-kit.md · relay-kit.md · installer-kit.md · ui-model.md
│   ├── server-host.md · app-core.md · app-kit-ui.md · cli-aism.md
│   └── lifecycle-kit.md · correlation-core.md · adapter-core.md · accessibility-kit.md
├── design/              ← normative visual implementation rules
│   └── typography.md       Athelas + Vanguard roles, tokens and embedding gate
├── release/             ← data inventory, QA evidence, release and external gates
│                           DevKit context: release/devkit-kontext.md
│                           Procedure: release/production-readiness-testing.md
├── experiments/         ← isolated evaluation methods and recorded decisions
└── guides/              ← task-oriented "how do I…" pages
    ├── getting-started.md   prerequisites, build, run, install hooks, verify
    ├── cli-reference.md      every `aism` subcommand and flag
    ├── development.md        toolchain, testing, module rules, how the project was built
    └── glossary.md           key terms in one place
```

### Reading paths

- **"I just want to understand it."** README → [architecture/overview.md](architecture/overview.md) → [architecture/state-model.md](architecture/state-model.md).
- **"I want to run it."** [guides/getting-started.md](guides/getting-started.md).
- **"I want to connect another AI client."** [guides/provider-integrations.md](guides/provider-integrations.md).
- **"I want to know how the window jump works."** [Fenstersprung-Analyse](experiments/window-navigation-method-analysis.md) → [Navigation Lab](../Experiments/WindowNavigation/README.md).
- **"I want to compare tracking sensors."** [Session-Tracking-Analyse](experiments/session-tracking-method-analysis.md) → [ausführbares Tracking Lab](../Experiments/SessionTracking/README.md).
- **"I need the runtime-subagent assessment."** [Subagent aggregation review](architecture/subagent-aggregation-review-2026-08-08.md).
- **"I want to know what it costs."** [Last, Indexierung, Queries und Caching](experiments/load-and-scalability.md) → `swift run -c release aism-load-lab --disk`, plus `scripts/load-burst.py` for the receiver.
- **"I want to change the code."** [guides/development.md](guides/development.md) → the relevant [modules/](modules/) page → [architecture/concurrency.md](architecture/concurrency.md).
- **"I want to create or change a branded surface."** [Typography standard](design/typography.md) → Brand Bookmark.
- **"I want the app ready, compatible, fast, and secure."** DevKit context → [Production-Readiness-Testing](release/production-readiness-testing.md) → [last verification](release/production-readiness-verification-2026-10-17.md).
- **"What does <term> mean?"** [guides/glossary.md](guides/glossary.md).
- **"Why was it built this way / what's next?"** [roadmap.md](roadmap.md) and the detailed [improvement and MVP plan](improvement-and-mvp-plan.md).

## Facts at a glance

- **Platform:** macOS 14 or newer. The compile floor is audit-verified; the
  automated suite last ran on macOS 27.0.1 (2026-11-03), real-system checks
  exist only for macOS 26, and the 14.x system matrix is still open.
- **Language / build:** Swift 5.9, Swift Package Manager. **No external dependencies** (only Apple system frameworks).
- **Toolchain:** a full Xcode install is required (the Command Line Tools alone lack XCTest). See [guides/development.md](guides/development.md).
- **Privacy:** session processing is local; no telemetry or background network service; prompts and answers are never persisted or logged. The only product requests are the documented balance lookups in [ADR-021](architecture/adr-021-provider-accounts-and-quota-sources.md), made when the user opens the usage overview or settings. The explicit Support button opens the public issue page in the default browser.
