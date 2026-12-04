# Provider live acceptance — 2026-08-16

This sheet records availability and the evidence actually reached on the
reference Mac. It deliberately keeps hook delivery, local-source evidence and
mere catalog declaration separate.

| Provider | Installed client | Version | Current real evidence | R5 status |
|---|---|---|---|---|
| Claude Code | yes | 2.1.223 | configured; local source observed on the reference Mac | full live lifecycle matrix open |
| Codex | yes | 0.144.1 | local recovery source observed; native hooks and OTel configured but not fully live-accepted | open |
| Gemini CLI | no | — | automatic setup exists; client unavailable on this Mac | blocked by environment |
| Grok | yes | 1.0.4 | structural local source/path evidence only | open |
| Kimi Code | yes | 0.34.0 | structural local source/path evidence only; real open-file liveness unproved | open |
| Qwen Code | yes | 0.21.7 | ownership-safe auto-setup and real hook delivery passed; foreign settings preserved | focused slice passes; full R5 matrix open |
| Mistral Vibe | no | — | declared adapter only | blocked by environment |
| Llama | no | — | declared adapter only | blocked by environment |
| DeepSeek | no detected client | — | catalog declaration only | blocked by environment |
| GLM | no detected client | — | catalog declaration only | blocked by environment |

The focused Qwen run proved current-client invocation, managed hook delivery,
owner-only configuration, preservation of foreign keys and reversible managed
configuration. It did not by itself prove all ten R5 criteria such as parallel
session separation, offline recovery and every lifecycle transition.

No prompt, answer, raw notification, captured title, real project path or
session identifier is recorded in this sheet.

## Next acceptance order

1. Claude Code, because `INT-002` names its exact hook path.
2. Codex native hooks and OTel as separate channels.
3. Qwen full lifecycle/parallel/offline matrix, building on the focused pass.
4. Grok and Kimi local-source/liveness behavior.
5. Gemini, Mistral, Llama, DeepSeek and GLM only when their real clients are
   available; until then product wording must remain adapter/declaration level.
