# Editor extension sessions: research

Date: 2026-10-01. Trigger: a Grok session in the "Grok Build for VS Code
(Community)" extension was not recognised.
Plan: editor extension sessions.

## What AISM sees today

Session counts in the local state on 2026-10-01, by provider and host:

| Provider | Host `vsCodeFamily` | Other or unknown host |
|---|---:|---:|
| `claude-code` | 29 | 4 |
| `codex` | 6 | 4 |
| `grok` | 0 | 0 |

The Claude Code and Codex extensions run the vendor's own CLI binary
(`anthropic.claude-code-*/resources/native-binary/claude`,
`openai.chatgpt-*/bin/macos-aarch64/codex`) with the user's normal
configuration, so the hooks AISM installed fire and the sessions arrive with
the editor as host. These extensions need no extra work.

## The Grok extension

Installed: `pawelhuryn.grok-vscode-phuryn` 3.19.3, "Grok Build for VS Code
(Community)", third-party (not xAI), 32 140 Marketplace installs.

- It is a GUI for ACP agents. It launches `~/.grok/bin/grok agent stdio` as a
  child of VS Code's `Code Helper (Plugin)` process.
- It can also drive Codex and Claude through ACP adapters
  (`grok.codexCliPath`, `grok.claudeCliPath`). The extension identity
  therefore does not determine the provider; the spawned backend does.
- The CLI path is configurable (`grok.cliPath`).

Why AISM misses it:

1. `GrokLocalSource` discovers sessions only through
   `~/.grok/active_sessions.json`. That roster was empty while the extension's
   session was live: ACP sessions are not registered there.
2. No Grok `SessionStart` reached AISM when the extension opened its session
   at 14:25:50, although AISM's Grok hooks are installed. Whether hooks fire
   on a prompt in ACP mode is unmeasured (needs one real prompt).
3. The session's `events.jsonl` held only MCP start-up events at that point;
   whether ACP turns write the turn edges the reader classifies is unmeasured.

Exact evidence that does exist: the `grok agent stdio` process (PID 81271)
held exactly one file open for writing under `~/.grok/sessions`:
`%2FUsers%2F...%2FAISM/01a0f76d-.../events.jsonl`. The directory names give
the session ID and the percent-encoded working directory, and the process
gives PID, start time and ancestry (up to the editor).

## Four kinds of AI extensions

| Kind | Examples on this machine or in the registries | Where the agent loop runs | Tracking path |
|---|---|---|---|
| A. CLI wrapper | Claude Code, Codex (`openai.chatgpt`), OpenCode (`sst-dev.opencode`) | the vendor CLI as a child process | existing hooks/plugins; host = editor. Done |
| B. ACP front end | Grok Build GUI, other ACP clients | an ACP agent process (`grok agent stdio`, `codex-acp`, `claude-acp`, ...) | open session file holder; ACP proxy; hooks if the agent fires them in ACP mode |
| C. In-extension agent | Cline, Kilo Code, Roo, GitHub Copilot Chat | inside the extension host, no separate process | provider-specific contract only (Cline hooks dir, `aism emit`); no generic path |
| D. Chat-only API client | most "Grok Chat"-style extensions | no local agent loop | out of scope, never shown as sessions |

The Marketplace search for "grok" alone returned 15 extensions spanning all
four kinds (from the community Grok Build GUI to regex "Grok Pattern" tools),
so names are not evidence.

## Sources for attribution

- **ACP registry** (`github.com/agentclientprotocol/registry`, 42 agents on
  2026-10-01). Each `agent.json` names the distribution and launch arguments,
  e.g. `grok-build`: npm `@xai-official/grok`, args `agent stdio`. This gives
  an exact process signature per ACP agent, independent of which extension
  launched it.
- **ACP prompt turn** (agentclientprotocol.com): `session/prompt` starts a
  turn, its result carries `stopReason` (`end_turn`, `max_tokens`,
  `max_turn_requests`, `refusal`, `cancelled`), `session/request_permission`
  asks the user, `session/cancel` cancels. AISM's `RuntimeBridge` already
  observes `session/prompt` and `session/request_permission` for Kimi's
  controlled ACP mode.
- **VS Code Marketplace** (`/_apis/public/gallery/extensionquery`, public)
  and **Open VSX** (used by Cursor and Windsurf): extension IDs, publishers,
  install counts. Useful for the development-side radar, not for the app.

## Attribution rules derived from this

1. The provider comes from the agent process (executable path or registry
   signature) or from an explicit hook/plugin, never from the extension's
   name or display text.
2. The host comes from process ancestry (`Code Helper (Plugin)` and the
   editor bundle above it), as for the CLI wrappers today.
3. The session comes from an exact artefact: a hook payload, an ACP
   `sessionId` seen by a proxy, or a session file held open by that process.
   A process alone is not a session.
4. Two processes holding the same session file is ambiguity and yields no
   process binding (as in `HolderAccumulator`). One ACP process may host
   several sessions, so one process holding two session files is two
   sessions, not ambiguity.
