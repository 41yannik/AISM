# The state model & the reducer

This is the conceptual heart of the project. If you understand this page, you understand what the tool actually *does*. The code lives in [DomainCore](../modules/domain-core.md).

## V3: Evidence Ledger before projected status

Each session retains the latest status and liveness evidence per `SensorID`.
The old single `providerStatus` slot remains only as a one-release rollback
projection. `FusionDecision` records activity, lifecycle, confidence, score,
supporting sensors, age, fixed reason code and unresolved conflicts.

Authority is runtime API → native hook → matching OTel event → verified local
artifact → process/window liveness. Multiple heuristics never become exact. Two
simultaneous disagreeing exact sensors produce `unknown + conflict`.

### V4 parent-link evidence and subagent projection

State schema V4 replaces the former mutable `parentSessionID` metadata value
with ordered `ParentLinkEvidence`: parent ID, sensor, confidence, observation
time and ingest sequence. Only fresh exact evidence may establish a link.
Older or heuristic observations cannot move an exact link; two different exact
links fail closed by clearing the usable relationship and retaining a conflict
marker. A V3 parent ID migrates as heuristic evidence and therefore does not
aggregate until a fresh exact event confirms it.

Fusion-mode aggregation is deliberately narrower than transcript discovery:
it requires a same-provider parent record and unambiguously live lifecycle for
every member. Missing parents, cycles, lifecycle divergence, conflicts, chains
beyond 16 levels, and children beyond the first deterministic 64 per root stay
as separate rows. Legacy and shadow projections always keep child records
separate because their rollback status slot cannot represent child evidence.

Child-derived fusion state is labelled in the UI. It cannot acknowledge the
root or trigger root-window navigation, because the aggregate does not retain
an exact child action target. No relationship is inferred from paths, CWDs,
PIDs, process timing, or nested transcript locations.

### V5 ordered model-identity evidence

State schema V5 adds a separate, content-free answer to “which model did this
client report?” The host client remains `SessionKey.provider`; a Qwen Code
session using a DeepSeek or GLM model is therefore still a `qwen-code` session.
DeepSeek and GLM are not promoted to locally observed host clients by this
field. That rule lives in the tables production actually reads —
`LocalSourceRegistry.readingProviderIDs` (which local layouts exist) and
`ProviderIntegrationManager` (which clients AISM configures), where both ids
are inert — rather than in a separate alias catalogue beside
`AIProviderCatalog`; the tests pin it at those two boundaries.

The stored value is `ModelIdentityEvidence`, not a last-writer-wins string. It
contains the normalized vendor/model IDs together with sensor, confidence,
observation time and ingest sequence. Only fresh exact evidence is eligible.
An older or weaker candidate can neither replace a stronger value nor create a
conflict. Two different, ordered exact claims fail closed: the usable identity
becomes unknown and both claims remain as a sticky, auditable conflict.

V2, V3 and V4 files migrate explicitly to V5 without inventing a model. A V5
file is validated before use; malformed identities, non-exact evidence or
invalid conflict pairs drop only the affected session through the existing
repair-and-backup path.

### V6 ordered process identity

`SessionIdentity.processEvidence` records source, confidence, observation time
and ingest sequence independently of activity and liveness clocks. An older
or weaker claim cannot replace a binding or its navigation ancestry/TTY.
Equal timestamps use confidence first. Equally strong claims are applied in
ingestion order, so the later-applied claim wins; this is not a first-value latch.
System/process probes, AX observations and UI actions cannot establish or
advance process ownership, even if they carry process fields.
Weak corroboration cannot advance an exact binding's clock. A fresh exact
`sessionStart` can replace an ended session's identity; metadata cannot.
An admitted process generation change clears the previous generation's tree,
parent PID and TTY before accepting the replacement metadata.

V1–V5 files migrate explicitly to V6. Existing PID/start pairs survive, while
their ordering evidence starts absent. A legacy binding can be corroborated
or replaced by exact evidence no older than its retained metadata clock.
Weak corroboration does not downgrade unknown legacy authority and therefore
cannot enable a later weak replacement. V6 coordinates round
trip and participate in sequence validation. Read-only migration leaves the
file untouched; writer migration backs up the original before a save.
Older binaries cannot read V6: rollback requires the preserved pre-migration
state, not opening V6 state with a V5 writer.

This protects ordering, not adapter ownership. A kernel PID/start pair alone
does not prove which session owns it; Grok/Qwen association remains a separate
RF-02 substep. Replacing a previously exact binding through heuristic-only
recovery remains refused until an exact source confirms the successor.

**Arbitration rules (2026-08-02).** Exact evidence outranks a newer weaker
witness only for `authoritativeFreshness` (10 s), not for its complete TTL. The
field carried exactly this contract from the start but was never read, so a hook
witness from minutes ago outranked fresh contradicting evidence from every other
sensor: a finished turn kept rendering as `working` until the 600 s hook TTL ran
out. Four rules now apply, in this order:

1. **Dominance is bounded.** Beyond `authoritativeFreshness` the newest witness
   decides the activity and the displayed confidence follows that witness down.
2. **Valid beats expired.** An aged-out witness never outranks a still-valid one,
   however recent it is.
3. **Refuted stays refuted.** A witness that a clearly newer one contradicted is
   dropped. When the refuting evidence expires the row admits `unknown` instead
   of resurrecting the old status.
4. **Blocking states yield only to exact evidence.** `needsInput` and `error`
   keep their full TTL against anything weaker, because hiding a pending prompt
   stalls the session while showing it too long only costs a glance.

**Expiry rule (2026-07-31):** when every status witness has aged past its TTL
(`confidence = unknown`, fusion reason `.expired`), the projected activity is
forced to `unknown` and a still-`live` lifecycle is demoted to `stale`. A
process that is still running must not keep a concrete `error`/`working` row
alive after the evidence that produced it is gone. The same rule applies to
the legacy/shadow projection so the menu bar and the fusion path stay aligned.

## A session's status has four independent dimensions

One flag cannot capture activity, acknowledgement, confidence, and lifecycle at once. So a session's status is four separate values:

| Dimension | Values | Answers |
|---|---|---|
| **ActivityState** | `working`, `needsInput(reason)`, `turnFinished`, `idle`, `error`, `unknown` | What is the assistant doing? |
| **AttentionState** | `seen`, `unseen` | Have *you* looked at the result? |
| **Confidence** | `exact`, `heuristic`, `unknown` | How sure are we? |
| **Lifecycle** | `live`, `stale`, `closed` | Is this info current? |

- `needsInput` carries a **reason**: `permission` (approve a tool), `question` (answer the assistant), `elicitation` (a dialog), `sessionLimit`, or `interrupted`.
- `turnFinished` means no current turn is running. The monitor presents it as green because the session can receive a new task.
- `stale` means "we had info, but after a restart/wake we haven't re-confirmed it" — it is deliberately distinct from `live`.

## How events change the state

State only ever changes by feeding a `SessionEvent` to the pure function `Reducer.reduce(state, event) → state`. Normalized lifecycle events from every provider map to these effects:

| Hook / notification | ActivityState | Attention | Notes |
|---|---|---|---|
| `SessionStart` | `idle` (create/reactivate) | `seen` | also sets `exact`, `live`; carries **no** signal yet (see below) |
| `UserPromptSubmit` | `working` | `seen` | clears a pending `needsInput` |
| `PermissionRequest` | `needsInput(.permission)` | `unseen` | adds the tool name to `pendingToolNames` (a set); parallel tool batches can leave more than one open |
| `Notification: permission_prompt` | `needsInput(.permission)` | `unseen` | classification-only; never notification body text |
| `Notification: agent_needs_input` | `needsInput(.question)` | `unseen` | |
| `Notification: elicitation_dialog` | `needsInput(.elicitation)` | `unseen` | |
| `Notification: agent_completed` | `turnFinished` | `unseen` | |
| `Notification: idle_prompt` | `turnFinished` | `unseen` | **does not** override a pending `needsInput`; also re-confirms liveness |
| `PostToolUse` / `PostToolUseFailure` | see notes | — | maps to `toolCompleted`: if the completed tool name is in `pendingToolNames`, remove it; when the set empties, status becomes `working` and attention `seen`; if no matching pending name, liveness only |
| explicit `permissionResolved` | `working` | `seen` | when a provider emits a dedicated resolution hook |
| `Stop` | `turnFinished` | `seen` if window focused, else `unseen` | |
| `StopFailure` | `error` | `unseen` | |
| `Interrupt` | `needsInput(.interrupted)` | `unseen` | interrupted work is never presented as finished |
| `SessionEnd` | — | — | sets `lifecycle = closed` |

Claude Code does not fire a hook when a permission dialog is answered (the
answer is a keypress inside its own UI). Without `PostToolUse` matching, a
`PermissionRequest` would stay yellow until the next prompt or `Stop`. Only the
fixed `toolName` vocabulary crosses the relay boundary; `tool_input` never does.
Without `tool_use_id` on the permission contract, two concurrent prompts for
the **same** tool name are not distinguishable.

Two more event kinds don't come from hooks: `markSeen` (the UI confirming you looked — changes attention only) and `markStale` (recovery marking a session unconfirmed).

### A session earns its signal at the first turn

`metadata.firstPromptAt` is stamped once, by the first status write that is
`working`, `needsInput`, `turnFinished` or `error`. `SessionStart` alone does not
set it, so a freshly opened prompt nobody has typed into carries no signal:
`SignalVisibility.carriesSignal` (UIModel) keeps it out of the rail, the board
and the menu-bar count until the first turn exists. Both surfaces call the same
predicate, so the badge count can never disagree with the panel.

It is anchored on any evidence of work rather than on `UserPromptSubmit` alone,
because Gemini has no prompt hook and a session recovered mid-turn never replays
one; a prompt-only rule would hide live sessions permanently. For the same
reason the filter requires `firstPromptAt == nil` **and** `activity == .idle`:
state written before the field existed decodes it as nil, and those sessions
must not vanish on upgrade.

The rule is deliberately UI-only. `SessionSort.shouldPresent` and therefore
`aism status` still list such sessions, so "AISM never saw it" stays
distinguishable from "AISM is not showing it".

## How the state becomes what you see

Two pure projections ([StatusSymbol / SessionSort](../modules/domain-core.md), rendered via [UIModel](../modules/ui-model.md)) turn a session into a symbol and an order:

| Symbol | Condition |
|---|---|
| 🔴 | exact, live `working` |
| 🔴? | heuristic, live `working` |
| 🟡 | `needsInput` |
| 🟢 | `turnFinished` or `idle` (ready for a new task) |
| ⚪? | unknown confidence/activity, or **any** `stale` session |
| ⚠️ | `error` |

The menu-bar counter counts only **live** sessions. The panel rail is ordered by the owner's rule, left to right: **finished (newest finish first) → needs-input → error → background work → working → unknown/stale → inactive** (`PanelOrdering`, UIModel). A state change moves a dot only after it has lasted 3 s, and the order freezes while the pointer is over a dot. The CLI, `aism status` and the diagnostics keep the urgency order of `SessionSort` (**needs-input/error → finished → working → unknown/stale → ready**); the two orders differ on purpose. The menu-bar badges also keep urgency order, so a rail that clips at its maximum width can hide an urgent dot there while the menu bar still shows it. `AttentionState` never changes the visible colour or the hover-card content.

## The invariants that make it trustworthy

These are the rules the reducer enforces — they are the reason you can rely on what the tool shows:

1. **Uncertain is never confident.** A `stale` session renders `⚪?` no matter what its last-known activity was; a stale "working" is never shown as 🟢. This is the project's central promise ("correctness over coverage").
2. **Idempotent.** An event whose `eventID` was already applied is ignored (a bounded 512-entry history), so duplicate or re-delivered events are harmless.
3. **Late events never rewind.** An observation older than the latest entry of
   the same sensor cannot replace it. A hook event older than the hook clock
   may refresh metadata but never rewinds activity/attention.
4. **`needsInput` persists** until a genuine positive follow-up (a new prompt, a stop); an `idle_prompt` does **not** clear it — being idle isn't the same as being answered.
5. **Focus changes acknowledgement, never activity.** Whether a window is focused only affects `seen`/`unseen`; it never changes visible status colour.
6. **Closed is hidden immediately, deleted after 24 h.** Ending a session hides it at once; the record is purged a day later. Age alone never ends a session while a verifiable agent process identity is still present. Reliable end evidence is an explicit `SessionEnd`, reconciliation after process/roster absence, or the unverifiable-stale end clock when no process identity exists. Presentation hide and state end are two clocks: the UI may drop a stale row (e.g. after 90 s process-missing) while the store still holds `stale`; state end follows the longer policy TTLs (e.g. 5 min process-missing reconciliation). Defaults, state machine and “window alone never ends” are normative in [session-end-detection.md](session-end-detection.md).
7. **Recovery downgrades, never invents.** After a restart/wake, every loaded `live` session becomes `stale` until re-confirmed — nothing from disk poses as current.
8. **"Nothing is running" and "I see nothing" are different answers.** (2026-08-03) The transcript readers keep filling the rail for `claude-code`, `codex`, `kimi-code` and `grok` even when the hook chain is dead, so a populated list is no evidence of health. `EmptyStateProjection` therefore emits its **dead** causes — `hostDegraded`, `hooksDisabledGlobally`, `integrationPointsElsewhere` and `integrationBrokenTarget` — regardless of how many rows are visible, and only the **partial** ones (`hooksMissing`, `notInstalled`) stay quiet while rows are present so an incomplete setup does not nag over a working list. `EmptyStateKind.indicatesDeadTracking` is the single predicate for that split; the panel banner and the menu-bar glyph both read it, and `StatusItemModel.trackingIsDead` carries the same verdict to the only surface that is always on screen. Before this the check was inverted: any visible row suppressed the sole health message, so a completely dead install looked exactly like a healthy idle one.
9. **Model identity is ordered evidence, not a label guess.** Only a fresh exact structured field can establish it. Older/weaker claims are ignored and exact disagreement yields unknown plus a retained conflict.

## Where each rule lives

Rules 1 and the symbol/sort tables are in `Projections.swift`; rules 2–5 and 9 are in `Reducer.swift`; rule 6 is `purgingClosed` + the `sessionEnd` case; rule 7 is `markingAllLiveStale`, applied by [SessionStore](../modules/session-store-kit.md) at construction. Rule 8 lives in `UIModel/EmptyState.swift` (`indicatesDeadTracking`) and is consumed by `PanelRootView` and `StatusItemController`; `testEveryDeadCauseEmittedWithRowsIsAlsoBannerWorthy` pins the projection and the banner together so a future cause cannot become invisible again. All of them are covered by the test suite.

## localStore-Evidenz

`EventSource` kennt seit der lokalen Sessionquelle den Wert `localStore`: den Zustand, den ein Provider selbst auf Platte schreibt, strukturell gelesen.

Schreibgates:

```
G1  strikt ältere Beobachtungen überschreiben nie
G2  .ax überschreibt .hook nicht innerhalb hookFreshness
G3  .localStore ebenso
G4  .localStore wird im Legacy-Slot nur bei strikt neuer Evidenz übernommen;
    in V3 bleibt frische exakte Hook-Evidenz bis zum TTL-Ende dominant
G5  .localStore schreibt nur .working, .turnFinished und die zwei strukturell
    erkennbaren Blocker: .sessionLimit und .permission (letzteres nur bei einer
    unbeantworteten Anfrage oberhalb der Verweildauerschwelle)
G6  .localStore schreibt niemals Attention
G7  .localStore-Evidenz ist immer heuristic
```

Der lokale Freigabe-Wartezustand (`localTurnAwaitingPermission`) ist die einzige
Ausnahme in G5, die nicht aus einem einzelnen Dateifeld folgt, sondern aus einer
Zeitbedingung: die Transkriptdatei muss eine unbeantwortete Freigabeanfrage als
jüngste klassifizierbare Zeile zeigen, **und** diese Anfrage muss die Schwelle
`permissionDwell` (3 s) überdauert haben. Die Schwelle ist keine Vorsichtsgeste,
sondern die gemessene Trennlinie: über 2958 Freigabevorgänge einer realen
Grok-Installation liegt der Median der Wartezeit bei 0 ms und das 99. Perzentil
bei 1452 ms, weil fast alle automatisch freigegeben werden. Ohne die Schwelle
würde jede dieser Millisekunden-Freigaben für einen Tick als „braucht dich"
aufblitzen. Für Grok ist das zugleich der einzige verfügbare Kanal: sein
Hookvertrag kennt `PermissionDenied`, aber kein `PermissionRequest`, das Warten
steht also in einer Datei oder nirgends. Fragen, Elicitations und generische
Fehler bleiben Hooks und Runtime-APIs vorbehalten.

`.localHeartbeat` erneuert ausschließlich die Frische. Es kann keine Session anlegen, keinen Wert ändern und keine beendete Session wiederbeleben. Die beiden Modelle behandeln ihn bewusst unterschiedlich:

- **Legacy-Slot** (v1-Semantik, Rollback-Pfad): der Herzschlag hebt `observedAt` des aktuellen Status an. Ein per Hook gesetztes `working` behält dadurch Quelle, Confidence und `activitySince`.
- **V3-Ledger**: der Herzschlag schreibt **nur seinen eigenen Sensor-Slot** als heuristische Evidenz. Er darf den Eintrag eines anderen Sensors nie neu stempeln, sonst hielte ein Dateiwatcher exakte Hook-Evidenz unbegrenzt „exakt". Ein Schreiben nach `source.defaultSensorID` würde zusätzlich Slots für Sensor-Instanzen erfinden, die nie etwas gesendet haben (OTLP lebt unter `otlp-http`, nicht unter `default`). Exakte Slots altern über ihre eigene TTL; den Anzeigezerfall regelt die `FusionEngine`.

Damit bleibt die ursprüngliche Beschwerde gelöst (ein zwölfminütiger Turn zerfällt nicht zu „unsicher"), aber die Kerninvariante gilt weiter: mehrere Heuristiken werden nie exakt.

`.localBackgroundActive` ist reine Metadaten-Evidenz: der Reducer schreibt monoton `metadata.backgroundActivityAt` und sonst nichts. Es ändert weder Status noch Attention **noch Liveness** (eine Datei-mtime ist schwächer als die Prozesssonde hinter einem Stale-Verdacht und darf ihn nicht wiederbeleben), legt keine Session an und belebt keine beendete wieder; die Aussage „Hintergrundarbeit" entsteht erst zur Projektionszeit über `SessionSort.isBackgroundActive` mit 90-s-Fenster, das **beidseitig** begrenzt ist: Stempel mehr als 2 s in der Zukunft (`backgroundClockSkewTolerance`) sind keine Evidenz und werden an Quelle, Reducer und Projektion verworfen; ein persistierter Zukunfts-Stempel wird vom nächsten gültigen Append geheilt statt ihn zu blockieren ([ADR-018](adr-018-background-activity-signal.md)). Das Feld ist additiv zu State v4 (fehlender Schlüssel dekodiert zu nil, per Migrationstest gepinnt).

### Write-Gate-Asymmetrie zwischen Legacy-Slot und V3-Ledger

G1–G4 schützen ausschließlich den einzelnen Legacy-Slot, weil dort genau eine Aussage gewinnen muss. Das V3-Ledger braucht diese Gates nicht: jeder Sensor besitzt seinen eigenen Slot und ist dort nur monoton in `observedAt`. Die Arbitrierung passiert zur **Lesezeit** in `FusionEngine.decide` (Autorität, TTL, Konflikt), nicht zur Schreibzeit. Beide Modelle laufen einen Release lang parallel; Abweichungen sind im Shadow-Modus messbar.

**`.localStore` darf `metadata.lastObservedAt` niemals anheben.** `isLateHook` vergleicht gegen diesen Zeitstempel, und der Herzschlag läuft dauerhaft; eine Anhebung würde die Hook-Uhr bei ≈`now` parken und jedes Hookereignis als verspätet verwerfen. Dafür existiert ein eigener Regressionstest.

Decay ist quellenabhängig: `localStoreConfidenceDecay = 90 s`, weil eine transkriptgestützte Aussage regelmäßig erneuert wird und ein fehlender Herzschlag selbst eine Information ist; `activityConfidenceDecay = 600 s` bleibt für Provider ohne Dateiquelle, bei denen Schweigen nichts bedeutet.

`EventSource` dekodiert unbekannte Rohwerte als `.system`, damit ein älterer Build die Zustandsdatei eines neueren nicht als beschädigt quarantänisiert.

### Ein Feld ohne eigenen Decoder ist eine unangekündigte Schema-Änderung

Ein nicht-optionales Feld, das ohne eigene `init(from:)`-Behandlung zu `SessionEvidence`/`ProviderStatusEvidence` (oder einem anderen Teil von `SessionRecordV3`) hinzukommt, macht jede ältere Session, die dieses Feld nicht kennt, ab sofort undekodierbar — reproduzierbar, nicht nur gelegentlich. Genau das ist `pendingToolNames` (Commit `4d9669f`) passiert: der Kommentar dort berief sich auf den `hostWindowToken`-Präzedenzfall, aber jenes Feld ist `String?` und wird von der synthetisierten `Decodable`-Konformanz automatisch als optional behandelt; ein `Set<String>` ohne Default ist es nicht.

Zwei voneinander unabhängige Netze fangen das jetzt auf: `StateMigrator` dekodiert das Sessions-Dictionary über einen verlustarmen Wrapper (`Persistence/StateMigrator.swift`, `LossyStateEnvelope`/`LossySession`), sodass eine einzelne undekodierbare Session nicht den Decode der gesamten Datei reißt. Und `validateAndNormalize` verwirft eine Session, die zwar dekodiert aber eine Prüfung verletzt, statt die ganze Datei zu quarantänisieren. Beide Fälle laufen in `StateMigrator.MigrationResult.repaired(_:droppedSessionKeys:sanitizedSessionKeys:)` zusammen, das zwischen einer verworfenen Session und einer nur bereinigten Metadatenangabe (unbrauchbare Modellidentität) unterscheidet; `FileStateStore` sichert die Datei vor dem Reparieren. Ein neues nicht-optionales Feld braucht trotzdem weiterhin `decodeIfPresent(...) ?? Default` in einem eigenen Decoder — die Netze verhindern Totalverlust, nicht den Verlust der einzelnen betroffenen Session.
