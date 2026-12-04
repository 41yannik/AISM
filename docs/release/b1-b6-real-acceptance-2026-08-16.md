# B1–B6 real-machine acceptance — 2026-08-16

Real AppKit, provider and interaction acceptance for the six product findings
in the open-product-issues register.
The run used the freshly packaged, locally signed `dist/AISessionMonitor.app`
from commit `cf02e39874263593b7934df1d03697e8cb3fa985`. The package manifest matched
that revision, exactly one GUI process owned the production socket, and the
socket self-test returned `ok: true`.

No screenshots, window titles, prompts, answers, credentials or provider file
contents are committed with this protocol. The observations below retain only
content-free status, timing, frame and configuration-shape evidence.

## Verdict

| Finding | Real-machine result | Evidence |
|---|---|---|
| B1 | **PASS** | A real Claude Code parent with fresh background-agent appends painted sky blue in the compact AppKit rail. After the final append, the same projected row returned to green after 93 s. |
| B2 | **PASS** | During more than six minutes of incoming Claude/Qwen changes, deliberate app switches and a Space round-trip, AISM never became frontmost and raised no session window without a row gesture. |
| B3 | **PASS** | The visible compact rail stayed at `199 × 52 pt`; no spontaneous "Bereits in diesem Fenster" pulse, reveal or toast resize occurred. |
| B4 | **PASS** | Escape in a foreign frontmost app kept the visible panel ordered in with the identical frame. A local Escape delivered to AISM changed its AX window count from one to zero; reopening worked normally. |
| B5 | **PASS (Qwen scope)** | Qwen Code 0.21.7 was detected, configured ownership-safely, and a real non-interactive session arrived through the hook channel as exact, live and terminal `turnFinished`. |
| B6 | **PASS** | With another app frontmost and again after a real Control-Right Space change, moving the pointer onto a rail chip opened the hover card without toggling the panel. |

These six findings are closed. They do **not** close the broader R4–R6 host,
provider, VoiceOver, clean-account, macOS-version or performance matrices.

## B1 — visible background activity and decay

The installed app was open in compact mode while a real Claude Code parent was
`turnFinished` and its `subagents/agent-*.jsonl` file continued to append.
AISM's persisted metadata contained a content-free `backgroundActivityAt`, and
the rail visibly painted the corresponding chip sky blue. The CLI projection
reported the same row with the `🔵` background-active role.

The final observed background timestamp was `2026-08-16T13:37:01Z`. With no
new append, the row was visibly green and the CLI projection reported `🟢` at
`13:38:34Z`: **93 s after the final stamp**, consistent with the unchanged
90 s policy plus scan scheduling. No subagent content was opened for this
decision; only file attributes and projected state were inspected.

## B2/B3 — quiet navigation and compact-panel stability

The rail was kept visible for more than six minutes while real provider state
changed, four ordinary frontmost applications were used, Escape was pressed in
a foreign app, and the active Space was changed and restored. Throughout the
run:

- the frontmost process was never AISessionMonitor unless explicitly targeted
  for the local-Escape delivery;
- no session window was raised without a rail/board row gesture;
- no already-here pulse appeared;
- the compact panel frame remained `origin 973,34; size 199 × 52 pt`; and
- no hidden-panel reveal or unprompted resize was observed.

## B4 — local-only Escape and continuous ordering

Starting with one visible AISM AX window, Escape was sent to the foreign
frontmost application. The AISM AX window count remained one and the frame was
byte-for-byte the same measurement (`973,34; 199 × 52 pt`). A key-down/up pair
for virtual key 53 was then posted directly to the signed AISM process. Its AX
window count changed from one to zero, proving the local monitor executed a
real `orderOut`. The menu-bar item reopened the panel successfully.

No panel disappearance occurred during the surrounding app and Space switches.

## B5 — real Qwen auto-setup and delivery

The reference account had Qwen Code 0.21.7 and an existing
`~/.qwen/settings.json` without a `hooks` key. On launch, AISM added exactly the
seven allowed lifecycle groups (`SessionStart`, `UserPromptSubmit`,
`Notification`, `PermissionRequest`, `Stop`, `StopFailure`, `SessionEnd`).

Configuration checks:

- all eight pre-existing non-hook top-level keys compared equal after merge;
- `disableAllHooks` was not set;
- `PreToolUse`, `PostToolUse`, `MessageDisplay`, `SubagentStart` and
  `SubagentStop` were absent;
- the updated settings file and pre-write backup were mode `0600`; and
- a second reconcile was idempotent (no additional backup/write).

A real non-interactive Qwen session exited successfully. At
`2026-08-16T13:29:36Z`, AISM held a `qwen-code` record whose source was `hook`,
confidence was `exact`, liveness was `live`, terminal was `true`, and activity
was `turnFinished`. No prompt or response field was inspected or persisted by
the acceptance.

## B6 — foreign-app and Space hover

The compact panel began with one AX window. After activating Terminal, the
panel remained visible. The pointer was moved off the panel and then onto a
chip; with the cursor position verified inside that chip, AISM's AX window
count changed from one to two as the detail card opened.

The pointer was moved away, Control-Right changed to another Space, and the
panel again remained visible with one AX window. Moving the pointer onto the
same chip changed the count from one to two again. Control-Left restored the
original Space. No panel toggle occurred between these checks.

## Remaining release gates

The following remain open and must not be inferred from this focused run:

1. the full R4 Cursor/Terminal/VS Code navigation matrix;
2. the complete R5 lifecycle matrix for every advertised provider;
3. the full R6 VoiceOver, multi-macOS, clean-account and performance matrix;
4. signing, notarization and distribution acceptance.
