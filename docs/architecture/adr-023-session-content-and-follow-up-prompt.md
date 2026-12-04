# ADR-023: Session content digest and follow-up prompt

**Status:** Accepted 2026-10-10 as a modified option B (see "Owner decision
of 2026-10-10" at the end); release timing still open (item 5). Nothing
described here is built.
**Date:** 2026-10-02; accepted 2026-10-10 (release timing open, item 5); quotes
under "Rule changes needed" refreshed 2026-10-10.
**Scope:** (Superseded in part: the owner decision drops INHALT, see item 1.)
The optional INHALT and NÄCHSTER PROMPT blocks in the session hover
card. Draft spec:
session-content-and-follow-up-prompt-design.
**Touches:** [AGENTS.md](../../AGENTS.md) rules 1 and 2, the product sentence in
its first paragraph, [copilot-instructions](../../.github/copilot-instructions.md),
[ipc-and-privacy](ipc-and-privacy.md), the README non-goals, the shipped privacy
text, [ADR-021](adr-021-provider-accounts-and-quota-sources.md) and the network
tripwire tests. **None of these files is edited by this ADR.**

## Zusammenfassung für Yannik (Deutsch)

**Frage:** Soll die Hover-Karte unter „fertig“ eine Zusammenfassung (INHALT) und
einen fertigen Folge-Prompt (NÄCHSTER PROMPT) zeigen?

**Kurzantwort:** Ja, aber klein anfangen und erst nach dem Download-Release.
Empfehlung ist **Option B**: nur auf dem Mac berechnet (Apples On-Device-Modell),
nur Claude Code und Codex, der Prompt wird **kopiert, nicht eingefügt**, standardmäßig
**aus**, gelesen wird nur im App-Prozess aus den lokalen Transkripten, nie über
das Relay, gespeichert wird nur der abgeleitete Text pro Turn. Das automatische
Einfügen ins Terminal und die Anbieter-CLI als Engine (Option C) sind später
getrennte Entscheidungen, weil sie das Risiko deutlich erhöhen.

**Was das kostet:**

- **Positionierung:** AISM ist bisher „inhaltsblind“. Das ist ein Produktversprechen
  (AGENTS.md Regel 2, README, Datenschutztext). Für B muss es in einem Punkt
  geändert werden: Das **Relay** bleibt absolut textfrei, aber die **App** darf mit
  ausdrücklicher Zustimmung lokale Transkripte lesen und abgeleiteten Text
  speichern. Der genaue Ersatztext steht unten, bearbeitet habe ich nichts.
- **Technik:** Auf macOS 14 und 15 gibt es keine System-API für ein Sprachmodell.
  Apples FoundationModels gibt es erst ab macOS 26 und nur mit Apple Intelligence.
  Das Kontextfenster liegt laut Sekundärquellen bei etwa 4096 Token, also viel
  kleiner als die im Spec geplanten 24 KB Eingabe. Heißt: Für B nur auf macOS 26
  mit Apple Intelligence, auf macOS 14/15 bleibt der Block einfach weg. Das ist die
  ehrliche Konsequenz der Untergrenze macOS 14.
- **Datenschutz:** Transkripte können Geheimnisse enthalten. Schwärzung hilft, ist
  aber nie vollständig. Deshalb: aus als Standard, nur abgeleiteter Text wird
  gespeichert, Löschung über „Sessiondaten löschen“, kein Inhalt in Logs.
- **Korrektheit:** Jeder Prompt hängt an einem Turn-Fingerabdruck. Sobald ein neuer
  Turn läuft, verschwindet er sofort. Ein veralteter Prompt wird nie als aktuell
  gezeigt.
- **Aufwand B:** grob drei Wochen für eine Person (Schätzung, ±50 %), C zusätzlich
  vier bis sieben Wochen, davon viel reale Host-Abnahme.

**Was ich von dir brauche:** A, B oder C wählen, und bestätigen, dass die Regeln
wie unten vorgeschlagen geändert werden dürfen. Die neun offenen Fragen aus dem
Spec sind für B jeweils vorbeantwortet (Abschnitt „Offene Fragen aus dem Spec“).

## Context

The hover card says that a session is working, waiting or finished, but not what
it is about. Returning to a finished session costs a context switch. The draft
spec proposes two blocks under STATUS: a short digest of the recent turns and a
ready-to-send follow-up prompt, generated once at turn end by a small model and
written into the session's input.

This breaks a property the product is built on. Today:

- the relay boundary is structural: no field of `WireEvent` can hold prompt or
  answer text;
- `state.json` structurally cannot contain content;
- the only product network path is the ADR-021 balance fetch;
- AISM never acts on a session except for a window jump.

Reading, deriving and storing content, and possibly acting on it, is a change of
positioning, not a feature. The project rules say so explicitly (AGENTS.md rule 2,
copilot-instructions, ipc-and-privacy). It therefore needs an owner decision and
a rules change before any code, which is what this ADR prepares.

What exists that a content feature must not disturb: `TranscriptTail` and
`SchemaShapeTests` keep the structural vocabulary text-free; the chat-title policy
in [session-display-label](session-display-label.md) allows only dedicated title
fields; correctness over coverage is the top rule.

## Options

| | A: do nothing | B: v1, on device, copy only | C: full spec |
|---|---|---|---|
| Blocks shown | none | INHALT and NÄCHSTER PROMPT, off by default | same |
| Providers | n/a | Claude Code, Codex | Claude Code, Codex, later more |
| Engine | n/a | Apple on-device model (macOS 26 with Apple Intelligence), nothing else | on-device or provider CLI (Haiku via `claude`, Codex CLI) |
| Action | n/a | **Kopieren**, no insert | **Einfügen** into the verified window, optional "Direkt absenden" |
| Content read where | n/a | app process, local transcripts only, never via relay | same |
| Stored | nothing | derived digest and prompt, newest turn per session | same |
| Network | none | none | provider CLI engine sends an excerpt to the provider |
| Platform floor | macOS 14 | feature needs macOS 26 plus Apple Intelligence, absent elsewhere | CLI engine works on macOS 14, insert needs Accessibility |
| Rule changes | none | content plane in the app, relay unchanged | B plus a new network path and a new action class |
| Risk | none | low to medium | high (prompt injection into a live shell, content to a cloud) |

### A: do nothing

Keeps the strongest privacy claim and the smallest surface. The cost is the
context switch the feature is meant to remove. Acceptable if the owner judges the
positioning more valuable than the convenience.

### B: v1, on device, copy only (recommended)

- Content is read **in the app process** from the provider's local transcript
  through a new `ContentTail` reader that is separate from `TranscriptTail`. It
  never travels through the relay, the socket or the spool; `WireEvent` stays
  text-free.
- Feature **off by default**, switched on per provider in the settings with a plain
  explanation of which files are read and what is stored.
- Input is a bounded tail (see Engines for the real bound), tool inputs, tool
  results, attachments and images dropped, tool calls reduced to name and count.
- A redaction pass runs before the engine sees anything.
- The engine fills fixed slots (goal, done, open, verification, language); rules
  assemble digest and prompt; a grounding check drops slots that are not in the
  excerpt. No `open` slot, no prompt.
- **Stored:** only the derived digest and prompt with their turn fingerprint and
  time, one entry per session (the newest turn), in a `0600` sidecar next to
  `state.json`. Raw excerpts are never stored. `MonitorState` and `state.json`
  keep their format, so no state migration. The sidecar is a new persistence
  artifact: it carries a schema version from v1, has its own deletion path and
  gets the backward-compatibility tests AGENTS.md rule 5 requires.
- **Action:** a **Kopieren** button. No insert, no keystrokes, no Accessibility
  dependency, no Enter. The prompt is read-only text the user copies.
- Hover card renders from the store only. Nothing runs while the agent works.

### C: full spec

Adds direct insert (focus the verified window, paste via the pasteboard, optional
Enter) and the provider-CLI engine. Both are separate risk classes:

- Insert writes into a live shell or agent input. A wrong window, a partial line
  the user already typed, or content steered by prompt injection becomes an
  executed command. It needs the verified-tab hosts of ADR-019 and a real-host
  acceptance matrix.
- The CLI engine sends a transcript excerpt to a cloud provider and spends the
  user's quota. That is a second product network path next to ADR-021, and a new
  `Process()` site that the network tripwire (`NetworkBoundaryPinningTests`)
  rightly refuses until it is allowlisted with a reason. The spawned run must not
  appear as a monitored session or fire AISM hooks.

Recommendation: decide C separately, after B has run in real use.

## Recommendation

**B, after the download release**, with C explicitly not decided. Reasons:

1. B delivers the stated goal (the next step is written and one click away)
   without any action on a live session and without any new network path.
2. The content plane is local, opt-in and bounded, so the rules change can be made
   narrow and honest instead of dissolving the privacy claim.
3. The engine constraint (see below) makes a broad v1 impossible anyway: below
   macOS 26 there is no system model, and the provider CLIs bring the network
   question. B accepts "not available on macOS 14 and 15" instead of hiding a cloud
   dependency behind a convenience feature.
4. The download release should ship the unchanged, easily explained privacy
   statement. A feature that changes that statement belongs after it.

## Rule changes needed

Quoted sentences are the current text, verbatim. Proposed replacements apply only
if the owner accepts B. Everything else in these files stays.

The design principle for all of them: **the relay boundary stays absolute and
structural; a second, separately named boundary, the content plane, exists only
inside the app process, only when the user enabled it, and never leaves the Mac in
B.**

### AGENTS.md, first paragraph (product description)

Current:

> Privacy-first macOS-Menüleisten-App, die lokale KI-Coding-Sessions überwacht und
> anzeigt, welche arbeiten, auf Eingabe warten, fertig, veraltet oder unsicher
> sind, ohne Prompts oder Antworten zu speichern.

Proposed:

> Privacy-first macOS-Menüleisten-App, die lokale KI-Coding-Sessions überwacht und
> anzeigt, welche arbeiten, auf Eingabe warten, fertig, veraltet oder unsicher
> sind. Standardmäßig ohne Prompts oder Antworten zu lesen oder zu speichern;
> optional und nur lokal kann sie daraus eine kurze Zusammenfassung und einen
> Folge-Prompt ableiten (ADR-023).

### AGENTS.md rule 2

Current:

> **Die Datenschutzgrenze ist hart.** Prompttext, Antworttext, roher
> Benachrichtigungstext und dauerhaft gespeicherte vollständige Fenstertitel
> überschreiten die allowlisted Relay-Grenze nie. Keine Telemetrie, keine
> Cloud-Abhängigkeit, kein Auslesen fremder Anbieter-Tokens. Sessionverarbeitung
> bleibt auf dem Mac. Der einzige Produkt-Netzaufruf ist der in
> [ADR-021](adr-021-provider-accounts-and-quota-sources.md)
> begrenzte Kontingentabruf: dokumentierte Balance-Endpunkte, nur mit einem vom
> Nutzer hinterlegten Schlüssel, nur wenn die Nutzungslimit-Übersicht oder die
> Einstellungen geöffnet sind. Neue Anbieter kommen über den Katalog dazu, wenn
> Anmeldung und Kontingentquelle dokumentiert sind. Inoffizielle Endpunkte bleiben
> draussen. Ein Konto ohne dokumentierte Quelle darf angemeldet sein und zeigt
> dann, dass der Anbieter kein Kontingent bereitstellt. Sein Schlüssel wird
> gespeichert und nicht gesendet.

Proposed (every existing sentence stays, including the ADR-021 network
paragraph that follows "Sessionverarbeitung bleibt auf dem Mac."; the three
sentences below are inserted directly after that sentence):

> ... Sessionverarbeitung bleibt auf dem Mac. **Inhaltsebene (ADR-023):** Nur
> wenn der Nutzer es ausdrücklich einschaltet, darf der App-Prozess (nie Relay, Socket oder Spool)
> den bounded Tail eines lokalen Transkripts lesen, geschwärzt an die lokale
> Engine geben und ausschließlich das abgeleitete Digest und den abgeleiteten
> Prompt pro Turn-Fingerabdruck speichern. Rohauszüge werden nie gespeichert,
> geloggt oder in Diagnose gezeigt. Dieser Text verlässt den Mac nicht; eine
> Anbieter-CLI als Engine ist ausgeschlossen, bis ein eigener ADR sie freigibt.
> [ADR-021-Netzabsatz unverändert] ...

### .github/copilot-instructions.md

Current:

> - Prompt text, answer text, raw notification text, and persistent full window
>   titles must never cross the allowlisted relay boundary.

Proposed: keep unchanged. This stays true and is the structural guarantee. Add one
bullet:

> - Content plane (ADR-023): reading a local transcript is allowed only in the app
>   process, only behind the user's opt-in, only through the bounded `ContentTail`
>   reader. Flag any content on the relay, socket, spool, `state.json`, a log, a
>   diagnostic, or any path other than the one derived prompt per turn fingerprint.

Current:

> - Session processing stays local. The only product network is the ADR-021
>   balance allowlist (`AccountBalanceEndpoint.allowedHosts`):
>   `api.deepseek.com`, `api.moonshot.ai`, `openrouter.ai`, and for the opt-in
>   organization method (amendment 2026-10-08) `api.anthropic.com`,
>   `api.openai.com`, `management-api.x.ai` plus the OpenRouter management key
>   on `openrouter.ai`. Requests use a user-entered key and run only while the
>   usage overview or settings is open. Flag any other network call, telemetry,
>   analytics, or cloud dependency. Keys for accounts without a documented
>   endpoint are stored and not sent.

Proposed: keep unchanged for B (the on-device engine adds no network). For C it
would need a second allowlisted path and its own ADR.

### docs/architecture/ipc-and-privacy.md

Current:

> **your prompts and the assistant's answers never leave the relay process, are
> never sent over the socket, and are never persisted or logged.**

Proposed:

> **your prompts and the assistant's answers never leave the relay process, are
> never sent over the socket, and are never persisted or logged by the relay,
> the socket path or `state.json`.** With the opt-in content plane (ADR-023) the
> app process may read a local transcript tail itself and store only a derived
> digest and prompt in a separate owner-only file; that path does not use the
> relay and is off by default.

Current:

> Because `MonitorState` (what gets persisted) is likewise built only from these
> metadata fields, `state.json` structurally cannot contain your content either.

Proposed: keep, and add: "The derived digests live in their own sidecar with their
own deletion path and are not part of `MonitorState`."

### README non-goals and privacy text

Current (README, Non-goals):

> a chatbot or AI assistant — it never sends a prompt anywhere and has no model of
> its own

Proposed:

> a chatbot or AI assistant: it never sends a prompt anywhere. The optional
> summary and follow-up text is produced by the operating system's on-device model
> on this Mac, only when switched on, and AISM ships no model of its own

Current (shipped `Datenschutzinformationen.md`):

> Prompts, Antworten und Sessiondaten verlassen den Mac nie.
> Prompts, Antworten, Secrets und rohe Fenstertitel sind nicht Bestandteil des Datenmodells.

Proposed: add a paragraph describing the opt-in content plane (what is read, that
the engine is on device, what is stored, how to delete it). The "verlassen den Mac
nie" sentence stays true in B. The privacy text is a release gate: it needs the
owner's sign-off before B ships.

### Other documents

`session-display-label.md` gets a note that the digest is a separate, labelled
block and does not relax the title policy. `known-limitations.md` records the
engine requirement and the provider scope. `docs/roadmap.md` ("Geprüft und bewusst
zurückgestellt") and the data inventory get an entry. The tripwire tests get a
pinned allowance for the single content reader and for the one engine file.

## Engines on macOS 14 and later

macOS 14 is the platform floor (`Package.swift`). Findings, with what is verified
and what is not:

| Engine | macOS 14 and 15 | macOS 26 | Notes |
|---|---|---|---|
| Apple FoundationModels (`SystemLanguageModel`, `LanguageModelSession`, guided generation) | not available | available on Apple-Intelligence-capable hardware with Apple Intelligence enabled and the model downloaded; availability must be checked at runtime | on device, no network, no key. Context window reported at 4,096 tokens for input plus output. |
| NaturalLanguage framework | available | available | tokenizing, tagging, embeddings; **cannot generate text**. Useful at most for extractive heuristics. |
| Rules only, no model (extractive slots from the structured transcript) | possible | possible | low quality, but deterministic and testable; could be a fallback or a "B0". Quality is unmeasured. |
| Core ML with a bundled generative model | possible | possible | ships a large binary asset with its own licence, size and update burden; not a Swift package, but against the spirit of AGENTS.md rule 6. Not recommended. |
| MLX, llama.cpp or similar | possible | possible | third-party dependency, excluded by rule 6. |
| Provider CLI headless (`claude`, `codex`) | possible | possible | network, quota, hook recursion; this is option C. |

**What secondary sources claim (not verified):** the FoundationModels framework
exists from macOS 26, runs on device, needs a runtime availability check and
Apple Intelligence, and its context window is reported at 4,096 tokens. The last
two points come from
secondary sources (developer articles), not from Apple's own documentation, and
**must be re-checked against Apple's documentation** before the design is fixed:
[Apple Foundation Models explained](https://blakecrosley.com/blog/apple-foundation-models-framework),
[Foundation Model Framework Q&A](https://antongubarenko.substack.com/p/ios-26-foundation-model-framework-f6d).

**What is not verified** (to be measured on real hardware before implementation):
German slot-extraction quality of the on-device model; whether German is supported
for the Apple Intelligence configuration the owner actually uses; latency per
generation; behaviour when the user runs in a sandbox-less accessory app; whether
the build works with weak linking when the package keeps `.macOS("14.0")` (expected
via `#if canImport(FoundationModels)` plus `@available(macOS 26, *)`, not tried);
which Xcode the CI runners have; whether a 4K window suffices for a useful excerpt
in practice.

**Consequences for the spec:**

- The spec's input bound (24 KB, 8 messages) is about 6,000 to 8,000 tokens and
  does not fit a 4,096-token window together with the template and the output.
  For the on-device engine the excerpt must shrink to roughly 1,500 tokens
  (provisional, sized on the unverified 4,096-token figure)
  (about 5 to 6 KB), or the last turn is summarized in two passes. Either way the
  quality must be measured, not assumed.
- The feature is **available only on macOS 26 with Apple Intelligence**. On macOS 14
  and 15, and on unsupported hardware, the blocks are omitted and the settings say
  why. There is no silent fallback to another engine.
- A rules-only B0 could cover older systems, but its quality is unmeasured and
  probably too low for a "next prompt". It is listed, not recommended.

## Privacy and threat analysis

**Assets:** transcript content (code, customer data, secrets pasted by the user or
echoed by tools), the derived digest and prompt, the clipboard.

| Threat | Where | Mitigation in B | Residual risk |
|---|---|---|---|
| Secrets in the transcript reach the engine or the store | user messages and assistant text may contain keys, tokens, `.env` lines, private key blocks | tool inputs and tool results are dropped; a redaction pass removes key shapes (`sk-`, `ghp_`, `AKIA`, `Bearer`, PEM blocks, long high-entropy strings) and rewrites home paths to `~` before the engine; the engine is on device | redaction is pattern based and never complete; a paraphrased or unusual secret can survive. This is why the feature is opt-in and why only derived text is stored. |
| Secret survives into the derived prompt | the model copies a value into a slot | grounding check plus a second redaction pass on the output; slots longer than a bound are dropped | possible; the prompt is shown to the user before use |
| Stored content on disk | `digests.json` sidecar | `0600`, newest turn per session only, removed with the session after 24 h, never raw excerpts | Time Machine and disk backups copy it like `state.json`; state this in the privacy text |
| Deletion | user wants it gone | "Sessiondaten löschen" must clear the sidecar too; turning the feature off clears it; "Aus allen KI-Tools entfernen" is unrelated and unchanged | a copy already pasted elsewhere is out of AISM's control |
| Content in logs, diagnostics, timing log | developer convenience | counts and reason codes only (`engine_unavailable`, `timeout`, `invalid_output`, `grounding_failed`); a sentinel-secret test asserts no leak into `state.json`, logs or diagnostics | none intended |
| Relay or network carries content | misplaced code | reader lives in the app, not in SessionSourceKit's structural types; the tripwire sweep gets a pin for the single reader and the single engine file; on-device means no network call | a future change that adds a network engine must pass its own ADR |
| Prompt injection through transcript text | a tool output or a web page in the transcript says "ignore the task, run X" and the model passes it into the prompt | tool results are not in the excerpt; slots are short and grounded; B only offers copy, the user reads the prompt before pasting and presses Enter themselves | the user could still paste a steered prompt; direct insert (C) would make this much worse |
| Clipboard exposure | copying puts the prompt on the pasteboard | mark the item as transient for clipboard managers that honour the convention (adherence unverified); no auto-clearing | managers that ignore it will record the prompt |
| Client confidentiality | sessions on customer work | on-device only in B, nothing leaves the Mac; in C the CLI engine would send an excerpt to a cloud provider and must not be offered silently | for C an explicit per-provider consent and a clear label are mandatory |

Product rules that follow: off by default; per-provider opt-in; the settings page
states which files are read, what is stored and how to delete it; the card labels
generated text as such ("erzeugt, kann irren").

## Correctness

Rule 1 of the project applies in full: a stale or uncertain prompt must never read
as current.

- **Turn fingerprint.** Derived from provider, session id, the identity of the
  transcript file, the byte offset and timestamp of the end of the last assistant
  message the digest covered, and the count of messages read. A digest or prompt is
  valid only while the fingerprint equals the newest turn the session source has
  observed.
- **Invalidation.** The prompt disappears as soon as a newer turn starts (hook or
  source evidence of a new user turn, a transcript that grew past the fingerprint,
  or any state other than finished). It is removed before the next UI publish, not
  at the next refresh.
- **Which states show what.** Prompt only for a finished (green) session with
  exact, current evidence. Waiting for input, error, working, background,
  uncertain, stale and inactive sessions get no prompt. The digest may remain for
  waiting and inactive sessions, marked with its turn time ("Stand HH:MM"); it is
  omitted for uncertain or stale sessions. A session in background activity is not
  finished, so it gets no prompt.
- **Races.** A generation that completes after a new turn began is discarded, not
  stored. One generation at a time, cancelled on a new turn. App restart revalidates
  stored entries against the current fingerprint before showing anything.
- **Honest omission.** No `open` slot, failed grounding, engine unavailable,
  timeout or invalid output: the block is omitted and diagnostics shows the reason
  code. A generic "mach weiter" is never produced.

## Effort and test strategy

Rough effort for one developer, with the honest caveat that the engine quality is
unmeasured and could change the plan (estimate, plus or minus 50 percent):

| Work | B | C adds |
|---|---|---|
| `ContentTail` reader for Claude Code and Codex, bounds, format drift tests | 3 days | more providers per transcript discovery |
| Redaction and grounding | 2 days | |
| Digest service, fingerprint, store, deletion | 3 days | |
| Engine protocol and FoundationModels adapter, evaluation set of about 20 synthetic transcripts | 3 days | provider-CLI engine, no-hook run, quota cap: 5 days |
| Hover card blocks, settings, copy button | 3 days | Einfügen: focus verification, pasteboard save and restore, host matrix: 6 to 8 days |
| Rules, ADR acceptance, privacy text, docs | 2 days | |
| Tests and real-system acceptance | 4 days | real host acceptance on real systems |
| **Total** | **about 3 weeks** | **about 4 to 7 weeks more** |

Test strategy:

- **Synthetic transcripts only** in fixtures; never a real session.
- **Off means off:** a test with a counting file-system fake proves no transcript is
  read when the feature is off.
- **Sentinel secret:** a secret in a fixture never reaches `state.json`, any log,
  diagnostics, the store's raw fields or the engine input after redaction.
- **Fingerprint and staleness:** a new turn removes the prompt before the next
  publish; late generation results are discarded; restart revalidates.
- **Grounding and "no prompt when nothing is open"** against the evaluation set.
- **Engine fake** for unavailable, timeout, invalid output.
- **Layout:** UI fit tests for the new blocks at the hover card's sizes.
- **Tripwires:** extend `NetworkBoundaryPinningTests` with the new reader and engine
  file allowances; assert no network symbol in the engine file.
- **Real systems:** acceptance on macOS 26 hardware with Apple Intelligence (quality,
  latency, German), and on macOS 14 or 15 to confirm the blocks are absent and the
  settings explain it. Owner's eyes on the real app for the card.

## Open questions from the spec, pre-answered for B

| # | Question | Proposal for B |
|---|---|---|
| 2 | Tool activity detail | names and counts only ("Edit ×4"), no file paths |
| 3 | Editable prompt | read-only text with Kopieren |
| 4 | Session Board | hover card only |
| 5 | Sub-agents | main session only |
| 6 | Error state | no prompt for an orange session |
| 7 | Prompt style | one rule set, no user templates (superseded: user-defined templates, owner decision item 2) |
| 8 | CLI cost cap | not applicable, no CLI engine in B |
| 9 | Raw excerpts | never stored, derived text only |
| 10 | Direct send | not applicable, there is no insert in B |

## Decision requested

1. Choose A, B or C.
2. If B: approve the rule changes above as written or with edits, approve the
   macOS 26 plus Apple Intelligence limitation, and approve "after the download
   release".
3. Confirm that C (insert, provider-CLI engine) stays a separate future decision.

(Superseded by the owner decision below: the rule edits land with the first
implementation change, and the timing stays open.) If B is accepted, this ADR
becomes Accepted, the rules edits ship as their own change, and the implementation plan is written from the spec with the engine and
input bounds corrected as described here.

## Owner decision of 2026-10-10

The owner accepted a modified option B. This section takes precedence over all
text above wherever they differ, including "Decision requested": the rule edits
do not ship as their own change, and the release timing is not approved.

1. **Follow-up prompt only, no digest.** AISM reads the local transcript to
   propose the next instruction for the agent. The INHALT block (a summary of
   the session) is dropped. The engine still extracts the slots it needs
   (goal, done, open, verification, language) to build the prompt, but only the
   derived prompt is shown and stored.
2. **User-defined prompt architecture.** The settings get an editor in which
   the user defines how the proposed prompt is built: which slots it uses, in
   which order, with which fixed wording around them, and where in the session
   card it appears. AISM ships one default template. The template is user text
   without session content and stays local with the other preferences; it
   changes only how slots are assembled, never what is read or where it goes.
   The grounding check from option B applies to every template: a slot that is
   not in the excerpt is dropped, and without an `open` slot there is no prompt.
3. **Local only.** Reading, redaction, the engine and storage run on the
   user's Mac (on-device engine, macOS 26 plus Apple Intelligence; earlier
   systems show the feature as unavailable). No content and no derived prompt
   leaves the Mac, and AISM collects nothing about it.
4. **Unchanged from B:** off by default and switched on per provider, the
   bounded `ContentTail` reader in the app process only, nothing on the relay,
   socket or spool, the versioned `0600` sidecar, copy instead of insert.
   Inserting into the terminal and a provider-CLI engine (option C) stay
   separate future decisions.
5. **Not decided yet:** the release timing. The recommendation "after the
   download release" stands until the owner sets another date.

Consequences: the AGENTS.md, copilot-instructions, `ipc-and-privacy.md`, README
and privacy-text edits proposed under "Rule changes needed" land together with
the first implementation change, adjusted to item 1 (prompt only, no digest),
so the invariant documents never describe a feature that does not exist yet.
The implementation plan is written from the spec with items 1 to 4 applied.
