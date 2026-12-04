# ADR-024: Session Deck inside AISM

**Status:** Rejected 2026-10-23 (owner decision: Session Deck dropped)
**Date:** 2026-10-18
**Scope:** A fourth panel content mode (Session Deck, `.deck`, beside compact, board, and usage). This ADR decides the boundary for phases 2 to 5. It builds nothing.
**Outcome:** The owner dropped the Session Deck on 2026-10-23. The code built for it (canvas, hover cards, layout persistence, launch from the Deck) is removed; no Deck mode, preference or layout key is read any more. This record stays as history.
**Touches:** [AGENTS.md](../../AGENTS.md) rule 2, [.github/copilot-instructions.md](../../.github/copilot-instructions.md), [ipc-and-privacy.md](ipc-and-privacy.md), [panel-ui-design.md](panel-ui-design.md), README non-goals, [ADR-020](adr-020-session-usage-channel.md), [ADR-023](adr-023-session-content-and-follow-up-prompt.md). **It edits none of them.**

## Zusammenfassung für Yannik (Deutsch)

**Frage:** Baut AISM das Session Deck selbst, statt einer eigenen VS Code Erweiterung?

**Kurzantwort:** Ja, in AISM, in Phasen, jede für sich nutzbar. Owner-Entscheid vom 2026-10-18. Status Proposed, bis du ihn akzeptierst. Die Übergabe per Transkript-Zusammenfassung bleibt bei ADR-023.

**Phase 1:** Zeilen, die das Panel heute zeigt, gruppiert nach Arbeitsverzeichnis, Zähler je Status, keine Summen über Sitzungen hinweg. Sie läuft ohne diesen ADR. Phase 1b ersetzt die Zeilen durch eine freie Fläche mit Karten und Rahmen je Arbeitsverzeichnis (Owner-Entscheid 2026-10-19), Phase 1c zeigt die Kontingent-Pille im Deck-Kopf. Beide laufen ohne diesen ADR; Phase 1c braucht nur den Ein-Satz-Zusatz zu ADR-021 (Deck als Abruf-Fläche), der im Plan steht.

**Spätere Phasen:** Sitzungen nach Projekt, Zeitspanne, geschätzte aktive Zeit, Tokens je Umfang heute, 7 und 30 Tage. Nur Zeitstempel und Zähler.

**Was ich von dir brauche:**

1. Akzeptierst du diesen ADR (Proposed zu Accepted), oder änderst du Punkte?
2. Stimmst du dem Ersatztext für das README-Nichtziel unten zu?
3. Darf Phase 2 den von dir konfigurierten Projekt-Notizen-Ordner lesen (nur `**Pfad:**` und `status`, nur lesend, Standard aus)?
4. Darf Phase 3 nur Zeitstempel aus Transkripten lesen (begrenzt, keine Inhalte)?
5. Darf Phase 4 Aggregate in einer Cache-Datei speichern (v1, 0600, Löschung über „Sessiondaten löschen")?
6. Darf Phase 5 eine beendete Sitzung per Klick fortsetzen (feste Argumente, kein Shell, nur bekannte Sitzungs-IDs)?
7. Schwelle geschätzte aktive Zeit: 5 Minuten Standard, änderbar. Passt das?
8. Löscht das Ausschalten des Decks die Cache-Datei mit, wie ADR-023 es für seine Datei vorsieht?
9. Darf die Cache-Datei als Projekt-Schlüssel nur einen SHA-256-Wert des normalisierten Wurzelpfades plus die letzte Pfadkomponente als Anzeige speichern, nie den vollen Pfad?

Fragen 2 bis 6 sperren die Phasen 2 bis 5. Ohne Antwort auf 2 bis 6 startet nur Phase 1. Phase 1 braucht diesen ADR nicht.

## Context

Owner decision of 2026-10-18: Session Deck is built into AISM, not as a separate VS Code extension. Handoff stays on ADR-023's track.

The audit of 2026-10-18 verified: the store holds `cwd`, `workspaceRoot`, `startedAt`, and `lastObservedAt`. Claude passes `workspaceRoot` as nil; Codex passes `cwd`. Phase 1 groups by working directory (`workspaceRoot`, else `cwd`) and labels it "working directory", not "project". Real project naming starts in Phase 2. History caps at 32 entries per session; AISM purges closed sessions after 24 hours; the store alone cannot serve 7 or 30 day figures. `SessionSort.shouldPresent` hides closed sessions; a later phase must spec a new projection path off `MonitorState` first. The panel has three modes (compact, board, usage); Deck is the fourth.

Aggregation over 7 to 30 days contradicts the README non-goal. Resume creates a new action class. Both need this ADR.

## Decisions per feature

| Feature | Classification | Decision |
|---|---|---|
| Group presented rows by working directory | Allowed as is | Phase 1, no ADR. |
| Count by status per group | Allowed as is | Phase 1. Precedent below. |
| Per-row usage label in a group | Allowed as is (ADR-020) | Phase 1. Label unchanged; no summing. |
| Project-notes folder mapping | Allowed with opt-in | Phase 2. Read-only, default off. |
| Recent closed sessions (under 24 h) | Needs this ADR | Phase 3. New `MonitorState` path. |
| Span (`startedAt` / `lastObservedAt`) | Allowed with label | Phase 3. Nil yields unknown. |
| Token subtotals per project | Needs this ADR | Phase 3 or 4. Per-scope only. |
| Estimated active time from timestamps | Allowed with label | Phase 3. Bounds below. |
| Aggregates today / 7 d / 30 d | Needs this ADR | Phases 3 and 4, under README replacement. |
| Deck cache sidecar | Needs this ADR | Phase 4, rules below. |
| Focus a live session | Allowed as is (ADR-019) | Phase 5. Reuse `NavigationController`. |
| Resume an ended session | Needs this ADR | Phase 5, rules below. |
| Priority view | Needs a new ADR | Phase 6, separate plan. |
| Handoff via transcript summary | Forbidden (ADR-023) | Excluded. |

Status counts are not forbidden aggregation: [StatusItemModel.swift](../../Sources/UIModel/StatusItemModel.swift) already counts sessions by status across sessions. Token or time sums wait for this ADR, ship in Phase 3 or 4, and show per-scope subtotals only. Code never adds `.sinceObservationStart` and `.providerSessionTotal`.

## README non-goal change (proposed, not edited here)

Current text: README.md, "Non-goals", second bullet, bans history, monthly reports, budgets, and cross-session aggregation. Proposed replacement (Phase 3 applies it; no earlier phase edits README):

> - an analytics or reporting dashboard: AISM shows live session status and,
>   in the opt-in Session Deck, per-project counts, span, estimated active
>   time, and tokens for today, 7 days, and 30 days, derived on this Mac from
>   session timestamps and provider counters only and labelled as derived from
>   surviving local data. Monthly reports, exports, budgets, cost accounting,
>   and team reporting remain out of scope

The replacement keeps the ban on monthly reports, budgets, and cost accounting. Phase 6 needs a further README decision. The Deck adds no network path.

## New read sources

This ADR permits exactly two new read sources. Both stay in the app process; neither crosses the relay, socket, spool, or `state.json`.

1. **Bounded timestamp-only transcript reader (Phase 3).** Beside `TranscriptTail` in SessionSourceKit. Bounds: at most 64 MB per file, at most 2000 files per scan, only files modified within 31 days. It emits timestamps only, plus session ID and `cwd` as allowlisted keys: no prompt, answer, tool input, or tool result. Return types carry no free-text field; `SchemaShapeTests` must prove it. A partial trailing line waits for the next scan. Aggregates carry a surviving-transcripts label. The figure name is "estimated active time".
2. **Opt-in project-notes folder read (Phase 2).** User-configured path, default off, read-only. It parses only a `**Pfad:**` line and frontmatter `status`, no `prio`, `deadline`, or target-share field in Phases 1 to 5. No default path ships.

Settings disclose both sources before enablement.

## Sidecar cache rules (Phase 4)

1. The Deck stores aggregates in its own sidecar beside `state.json`, schema v1, mode 0600.
2. It stores only: project key, day bucket, estimated active seconds, span seconds, token counters per scope, computation timestamp. No text of any kind.
3. The project key is a SHA-256 of the normalized root path plus the display last-component. The sidecar never stores the full path. Same-named projects stay separate: the hash covers the full normalized path.
4. `state.json` keeps its schema. No schema change, no migration.
5. "Delete session data" ("Sessiondaten löschen") deletes the sidecar in the same operation. The sidecar registers with that path: its filename matches `BackupRetentionPolicy`, or `SessionStore.additionalCleanup` removes it. Tests run through `AppModel.clearSessionData`.
6. Turning the Deck off deletes the sidecar, as ADR-023 clears its sidecar on disable.
7. A corrupt or newer-version sidecar is preserved aside; the cache starts empty.

## Resume as a new action class (Phase 5)

Resume creates a new action class. This ADR permits it only under all of these rules:

1. **Unverified syntax.** Resume syntax for each CLI is unverified today. The implementer verifies it against the installed CLI help per provider and records the verified argv before implementation. Unverified syntax blocks implementation.
2. **Terminal host.** Resume opens a terminal host with the session's `cwd`: a bare `Process` has no TTY. The host is Terminal.app through a fixed AppleScript template, or the user's editor terminal.
3. **Click-only, resume-specific.** A resume-specific click-only policy owns the start. One click starts resume; no timer, tick, refresh, or permission grant does. `NavigationActivationPolicy` governs window activation, not process starts, and proves nothing here.
4. **Vetted executable.** AISM resolves the CLI through `ExecutableResolutionPolicy`. An unvetted executable refuses.
5. **Fixed argv, no shell.** AISM builds a fixed array from the verified syntax (resume flag plus session ID), starts without a shell, and puts no free text in any argument.
6. **Known ID only.** The ID must equal a provider session ID the store holds. Unknown, typed-in, or clipboard IDs refuse.
7. **Live sessions offer focus only.** A live session shows focus through `NavigationController` and no resume control. An ended session shows resume and no focus jump.
8. **No content.** Resume passes no prompt, summary, or brief.
9. **Tests.** A fake-launcher test records zero starts per refusal. A pin test covers the start site.

## Explicit non-goals

No network, telemetry, or cloud dependency. No prompt or answer text. No summaries or follow-up prompts. No writes to the project-notes folder (configurable). No handoff, no summary engine, no embedded terminal, no canvas, no second window. No `state.json` schema change. Phase 6 needs its own plan.

## Consequences

Phase 1 runs without this ADR: it groups presented rows by working directory and counts by status, under the `StatusItemModel` precedent. Phases 1b (free canvas with cards and working-directory frames, owner decision 2026-10-19) and 1c (usage pill in the Deck header) run without it as well; 1c needs the one-sentence ADR-021 amendment recorded in the plan. Questions 2 to 6 gate phases 2 to 5. Phase 3 first ships cross-session aggregation and applies the README replacement, settings disclosure, and privacy-text note in that same change; no earlier phase edits README.
