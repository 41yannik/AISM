# Security audit, 2026-11-09

Full source audit of AISessionMonitor at `031b3ea` with Cloudflare's
`security-audit` skill. This page states the security level, lists every open
lead with the fact that decides it, and orders the hardening work. A scoped
re-run (run-2, 2026-11-10) checked the hardening on `main` at `a6d180d`; its
verdicts stand in section 1 and in the run-2 status under section 5.

## 1. Summary

- **Confirmed vulnerabilities: 0.** No record carries a severity.
- **Open leads (`needs_validation`): 18 in run-1, 16 after run-2.** Each has a
  source trace from entry to sink, a named blocker and a bounded local test
  that would settle it.
- **Coverage: 31 units.** 16 covered without a finding, 14 produced the leads,
  1 is blocked on GitHub repository settings that the repository cannot show.
  Coverage closed: the critics after waves 1 to 4 added or reopened units,
  then the wave-5 critic and a distinct final-clean critic both found no
  further work.
- **Why nothing is confirmed.** This Mac cannot enforce the memory, process
  and disk limits the skill requires before target code runs, and the
  installed app holds AISM's fixed OTLP port `127.0.0.1:43183`, so no isolated loopback exists. Under
  the skill's rules nothing from the target was built, tested or executed. A
  lead that needs a runtime fact stays open. Zero confirmed findings is
  therefore a statement about what this run could prove, not a clean bill.

**Run-2 at `a6d180d` (2026-11-10).** The re-run covered the hardening range
`031b3ea..a6d180d` and carried every run-1 record forward.

- **Rejected: leads 2, 3, 6 and 7.** The current source refutes their root
  cause: the Keychain store deletes and re-adds instead of updating, the
  editor launcher takes only an existing absolute directory, every Codex
  reconcile that ends configured, unchanged or degraded repairs
  `config.toml`, `hooks.json` and `~/.codex` to owner-only modes, and the
  OTLP receiver caps connections and enforces header and total deadlines.
- **Narrowed, still open: leads 1, 4 and 5.** Each now rests on a fact
  outside the repository (section 5, run-2 status).
- **Carried forward: leads 8 to 18.** Their traced logic did not change,
  although some cited lines moved; run-2 re-verified each record and
  restated the root cause of lead 18.
- **New: leads 19 and 20**, both next to hardened code: the Keychain default
  keychain and the ManagedBackup copy mode.
- **Confirmed: 0.** The same host limits apply, so no target code ran.

The local attack surface is small and mostly well defended:
no third-party Swift code, an owner-only event socket, a field-by-field
allowlisted relay payload, a bearer-checked OTLP route, PKCE S256 for the
OpenRouter sign-in and vetted executable resolution for every child process.
The run-1 leads cluster in three places (run-2 rejected leads 2, 3, 6 and 7
and added leads 19 and 20, see the run-2 status in section 5):

1. **Decisions AISM makes for the owner or with the owner's secrets**
   (leads 1 to 4): the Antigravity hook answer, Keychain item adoption, the
   editor launcher argv and the colleague-beta checksum channel.
2. **The OTLP bearer token and receiver** (leads 5 to 7): a Codex `[otel]`
   block that outlives the receiver, a config file mode AISM sets once, and a
   pre-authentication phase without a connection cap or header deadline.
3. **Status integrity against invariant 1** (leads 8 to 18): evidence that is
   late, foreign or lost can still show as an exact live status.

## 2. Method and scope

| Item | Value |
| --- | --- |
| Skill | `security-audit`, upstream `cloudflare/security-audit-skill` at `c1c8a8c` (MIT), vendored with one local change (`disable-model-invocation: true`) |
| Profile | `standard`: reconnaissance, hunting in waves with post-wave coverage critics, one fresh verifier per candidate, structured records, one fresh Phase 5 verifier per record, reports |
| Source ref | `031b3ea` in a clean worktree; every file:line citation refers to it. Later on `main`, `4b0c31a` changes `EditorCLIChannel.swift` (launcher lookup split; the lead-3 sink moves from line 331 to 338) and `df9924d` reformats three Swift sources for the strict lint |
| Execution policy | `sandboxed-source-and-local-only`, run as source-only: every check is `method: source` with no artifact |
| Agent runs | 68: 4 reconnaissance, 18 hunters, 6 coverage critics, 18 candidate verifiers, 22 Phase 5 record verifiers (one per record plus four re-verifiers for the three material replacements) |
| Validators | `validate-findings.cjs` and `validate-coverage-ledger.cjs` pass on the final records and ledger |
| Run status | `complete` as a source-only run. Phase 5 changed three records materially; each change was applied only after a fresh re-verifier checked it against source |

Out of scope: signing and notarization, the live distribution path, real
provider homes and accounts, provider APIs and balance endpoints, deployed
endpoints and GitHub repository settings. The audit changed no source. No
lead below carries step-by-step reproduction; each names the invariant, the
source location and the test that settles it.

The full run output (architecture notes, coverage ledger, `findings.json`,
`REPORT.md`, `NEEDS-VALIDATION.md` with every trace and blocker) lives outside
the repository in `~/security-audit-skill/AISM/run-1/`.

## 3. Trust-boundary map

| Principal | Entry surface | Strongest existing control | Open leads after run-2 |
| --- | --- | --- | --- |
| Provider processes (same UID) | `aism-relay` stdin, `events.sock` | 0600 socket in a 0700 directory, schema and field checks in `HookContract/HookEventMapper.sessionEvent`, allowlisted `WireEvent` | 17 |
| AI agent acting inside a provider | Antigravity PreToolUse and Stop hooks | AISM is meant to observe only | 1 |
| Provider-written files | transcripts, rosters, quota rollouts | `openRegularFileForReading` (O_NOFOLLOW, O_NONBLOCK, S_IFREG), size caps; no bound on file-claimed timestamps | 10, 12, 13, 15, 18 |
| Other local macOS accounts | `127.0.0.1:43183` OTLP, OAuth loopback port, provider config backups | bearer token with constant-time compare, PKCE S256 plus 16-byte state | 5, 20 |
| Same-UID processes | Keychain default search list | none beyond service and account name | 19 |
| Exporters with batching or clock skew | OTLP LogRecords | delivery-lag downgrade to heuristic after 30 s | 8, 9 |
| Runtime proxies | `aism launch` (Codex, Kimi) | fixed argv, vetted executables | 14 |
| Window server and Accessibility | AX focused window, window registry | `NavigationVerifier` token comparison, ambiguity refuses activation | 16 |
| Persisted state and the wall clock | `state.json` on launch | 0600 file, migrator schema checks, recovery marks legacy liveness stale | 11 |
| E-mail channel to testers | colleague-beta ZIP | SHA-256 file inside the same ZIP | 4 |
| GitHub fork PRs | `security.yml` `claude-review` job | SHA-pinned actions; repository settings unknown | blocked unit |

## 4. Confirmed findings

None. See section 1 for why a source-only run cannot confirm.

## 5. Open leads (needs validation)

The order follows the reach of the weaker principal first, then the integrity
impact. It is not a severity. "Settles it" names the bounded local test or the
owner observation that turns the lead into a confirmed finding or a rejection.

| # | Lead | Location | Deciding fact | Settles it |
| --- | --- | --- | --- | --- |
| 1 | The relay answers `{"decision":"allow"}` on every installed Antigravity `ask_permission` and `ask_question` PreToolUse and every Stop, also when parsing failed; the same switch answers `allow` for `StopFailure` and `PermissionRequest`, which no installer registers | `RelayKit/AntigravityHookResponse.swift:37-39`, `Relay.swift:61-75` | Whether Antigravity treats that answer as the approval or only lets its own prompt appear | Owner checks the Antigravity hook contract and observes one dummy permission prompt; XCTest over every branch of the switch, `StopFailure` and `PermissionRequest` included, that the relay emits no positive decision |
| 2 | `KeychainSecretStore.setSecret` updates any pre-existing item with the same service and account, so the stored key inherits the creator's ACL | `AccountKit/AccountSecretStore.swift:115-184` | Whether macOS lets the ad-hoc signed app update an item another tool created without a prompt | Fake-store test that a foreign item is never adopted; owner check on macOS 14 and 26 with a dummy item |
| 3 | An event-claimed `workspaceRoot` or `cwd` reaches the VS Code-family launcher after `--new-window` without `--` or a directory check | `AccessibilityKit/EditorCLIChannel.swift:331`, `AppKitUI/AppDelegate.swift` `editorDestination` | Whether the launcher parses an option-shaped argument at that position | XCTest on the built argv with an option-shaped path |
| 4 | The colleague-beta DMG and its only reference hash travel in the same e-mail | `docs/release/colleague-beta-guide.md` steps 2.4 and 3, `friends-beta-plan-draft.md` section 0 | Whether testers received the hash over a second channel | Owner records the channel used per tester |
| 5 | The Codex `[otel]` block keeps sending the never-rotated bearer token to `127.0.0.1:43183` after quit, crash, `--otlp-port 0` or a failed bind | `InstallerKit/ProviderIntegrationManager.swift:2207-2215`, `reconcileCodexOTel` | Whether another local account can bind the port while AISM does not | Test with a temp provider home that the block is removed or disabled without a verified receiver |
| 6 | `~/.codex/config.toml` relies on a one-time `try? chmod 0600`; AISM never re-checks file or directory mode | `ProviderIntegrationManager.swift:2009`, `2263-2271` | Modes after an external `chmod` and a second reconcile | Temp-home test: chmod 0644, reconcile, expect 0600 and 0700 |
| 7 | The OTLP receiver accepts unlimited idle connections and waits for a header without a deadline before the bearer check | `OTLPKit/OTLPHTTPReceiver.swift:100-183` | The descriptor limit the app inherits from launchd | Sandboxed test that holds connections and expects a cap and a timeout |
| 8 | OTLP `time_unix_nano` and `observed_time_unix_nano` arrive as fixed64, the parser skips wire type 1, so late records count as fresh | `OTLPKit/OTLPLogsParser.swift:129-135`, `296-298` | Confirm the fixed64 type against upstream `opentelemetry-proto` | Parser test with a real fixed64 encoder |
| 9 | OTLP accepts stamps up to 300 s in the future; one record blocks newer hook status and liveness writes | `OTLPLogsParser.swift:136`, `DomainCore/Reducer.swift:426`, `519` | Whether real exporters ever send future stamps | Reducer test with a +299 s record followed by a hook Stop |
| 10 | Provider-file timestamps become `observedAt` and `receivedAt` of local-source events with no bound against the scan clock. Until the wall clock passes the stamp, one future-stamped transcript line, roster time or mtime takes the status slot from later hooks and keeps an ended or vanished session live in the default projection; a future transcript mtime even keeps a hook "working" status exact through the local heartbeat. After a restart the persisted future status keeps rejecting hook status, and in fusion mode the row stays live | `SessionSourceKit/LocalSourceScanner.swift:780-781`, `TranscriptTail.swift:190`, `DomainCore/Reducer.swift:410`, `519`, `909-934`, `Projector.swift:423`; fusion mode `SensorFusion.swift:506`, `517` | Whether supported providers ever write future or zone-mislabelled stamps, and how often a backward clock step leaves them | Reducer and projector test for both projections: hook Stop, then a local event at +1 h, then `sessionEnd` and `processMissing`, expecting a closed row |
| 11 | On launch the migrator and the recovery step re-bound only legacy liveness; persisted ledger slots stamped after the load clock (a backward clock step between quit and restart, a pre-quit future writer, or an edited `state.json`) outrank the recovery slot and fresh post-restart evidence until the wall clock passes them. `aism status` shows the row live; in the default GUI a restored future hook status refuses fresh status and, after the next process-probe confirmation, shows the restored activity as exact live | `Persistence/StateMigrator.swift:318-339`, `DomainCore/Reducer.swift:426`, `987-999`, `SensorFusion.swift:517`, `557`, `Projector.swift:423` | How often a backward clock step separates quit and restart on owner machines | Store test that restores a slot stamped +1 h with `now = T`, expecting a stale, non-exact row |
| 12 | A Grok rate-limit mark or usage stamp in the future reads as a current "Erreicht" until stamp plus 15 minutes, and a future or missing usage stamp picks the wrong "newest session" totals | `SessionSourceKit/GrokBackgroundTaskTracker.swift:339-345`, `GrokLocalSource.swift:476-479`, `AppCore/AppModel.swift:844-849`, `UIModel/ProviderUsageFacts.swift:62-66` | Whether the Grok CLI ever writes stamps ahead of the AISM clock | Presenter test with a mark at +1 day expecting no current label; usage test with an unstamped newer line |
| 13 | A Codex `token_count` line without a parseable timestamp stamps its quota windows with the receipt clock, so an old reading passes the sign-in gate and replaces a newer one; the plan path already refuses this case | `SessionSourceKit/CodexLocalSource.swift:643`, `678`, `CodexQuotaFile.swift:57`, `AppCore/AccountsModel.swift:1814-1820` | Whether any Codex CLI version writes such lines | Quota-file test with an unstamped older rollout, expecting the stamped reading to win |
| 14 | Kimi ACP correlation ignores message direction and can emit a false exact Stop | `RelayKit/RuntimeBridge.swift` `kimiSignals` | Whether client and agent JSON-RPC ids overlap in practice | Observer test with colliding ids in both directions |
| 15 | A Claude Code roster entry without `startedAt` skips the PID-reuse guard, so a reused PID keeps a dead session live | `SessionSourceKit/ClaudeCodeLocalSource.swift:89`, `210-220` | Whether any Claude Code version writes entries without `startedAt` | Roster test without the key, expecting `skippedPidReuse == 1` |
| 16 | The focused-window AX fallback reconciles an unregistered same-folder sibling onto the target token | `AccessibilityKit/AXWindowRegistry.swift:64-83`, `AXClient.swift:92-96` | Runtime reachability with two same-basename VS Code windows | Registry test with a stale window inventory |
| 17 | Over-capacity socket connections close unread after the relay counted its write as delivered, so events are lost instead of spooled; per-read timeouts let a slow peer hold every slot | `ServerKit/EventSocketServer.swift:106`, `278-284`, `RelayKit/SocketClient.swift:47-63` | That a backlog-queued AF_UNIX write succeeds before the server closes | Socket test with 17 concurrent writers, expecting zero lost events |
| 18 | `CodexQuotaFile.tail` opens rollouts with `FileHandle(forReadingFrom:)` and `readToEnd()` on the main actor: a FIFO blocks, a device link reads without end | `SessionSourceKit/CodexQuotaFile.swift:101-126` | macOS `seekToEnd` behaviour on device links | Temp-home test with a FIFO named `rollout-x.jsonl` |

### Run-2 status (2026-11-10, `a6d180d`)

The table above is the run-1 record at `031b3ea`. Run-2 decides the targeted
leads as follows; its line numbers refer to `a6d180d`.

| # | Run-2 verdict | Reason |
| --- | --- | --- |
| 1 | Open, narrowed | StopFailure, PermissionRequest and every other event now answer `{}`. PreToolUse and Stop still answer `allow`, also on an unreadable payload (`RelayKit/AntigravityHookResponse.swift:38-40`, `RelayKit/Relay.swift:62-66`). That is safe only if Antigravity treats `allow` as "defer to the default policy". `docs/guides/provider-integrations.md` paraphrases the contract without quoting it, and no real client was observed |
| 2 | Rejected | `setSecret` deletes every match and adds a fresh item; it returns before any write when the delete is refused, and no `SecItemUpdate` call remains in `Sources/` (`AccountKit/AccountSecretStore.swift:205-223`) |
| 3 | Rejected | Every launcher argv that carries a root goes through `EditorCLIChannel.launchablePath`, which accepts only an existing absolute directory other than `/` (`EditorCLIChannel.swift:368-375`); hook and OTLP ingest drop non-absolute paths |
| 4 | Open, narrowed | The guide adds a messenger hash, but the comparison sits inside an optional block (`colleague-beta-guide.md:46-49`, step 4 at `:69-76`), so the default install path binds nothing out of band. Settles it: the owner records per tester whether the messenger hash was compared before "Trotzdem öffnen" |
| 5 | Open, narrowed | A clean quit, a failed bind and a start whose unattended reconcile runs withdraw the block and the token. A crash leaves the block pointing at `127.0.0.1:43183`. The next start deletes only the token; it removes the block only when the unattended reconcile runs, which needs automatic provider setup on, no persisted opt-out, no pending onboarding and a permit from the shared write guard (`AppKitUI/AppDelegate.swift:134-137`, `:337-353`, `:736`, `AppCore/ProviderSetupOptOutPolicy.swift:48-53`, `InstallerKit/ProviderIntegrationManager.swift:316-318`, `:2017-2021`), so while any of these fails the crash-left block survives every start and quit. Settles it: a temp-home test of the crash-left state, plus an owner check whether a second local account can bind the port meanwhile |
| 6 | Rejected | Writes go through `OwnerOnlyModes.write` (temp file created and fchmodded 0600 before the first byte, then renamed), and every reconcile that ends configured, unchanged or degraded repairs `~/.codex`, `config.toml` and `hooks.json` without spending the unattended write budget (`ProviderIntegrationManager.swift:2185-2206`); a reconcile blocked by a malformed config repairs nothing, and the next successful one does |
| 7 | Rejected | At most 16 connections with eviction of undecided slots, a 5 s header deadline and a 15 s total deadline (`OTLPKit/OTLPHTTPReceiver.swift:259-311`). A fast reconnecting local peer can still evict the exporter's undecided slot; that is the documented residual of P1.3, not this lead |
| 8-17 | Open, carried forward | Traced logic unchanged; each record re-verified at `a6d180d`. Moved citations: lead 8 `OTLPLogsParser.swift:303-305`, lead 12 `AppModel.swift:844-850`, lead 13 `AccountsModel.swift:1919-1927` |
| 18 | Open, root cause restated | Source unchanged; Phase 5 restated the root cause: `tail` opens with `FileHandle(forReadingFrom:)` instead of `openRegularFileForReading` (no `O_NONBLOCK`, `O_NOFOLLOW` or `S_IFREG` check), `readToEnd()` has no byte cap, and `newestRollouts` filters by file name only (`SessionSourceKit/CodexQuotaFile.swift:113-125`, `LocalFileSystem.swift:149-160`) |

Two new leads, both `needs_validation`:

| # | Lead | Location | Deciding fact | Settles it |
| --- | --- | --- | --- | --- |
| 19 | Saved API and admin keys go into whichever keychain is the user's default. Without a pinned path the query sets neither `kSecUseKeychain` nor a search list, so a same-UID process that redirects the default keychain may receive them in a keychain file it controls | `AccountKit/AccountSecretStore.swift:138-143`, `211-218` | Whether a same-UID process can change the default keychain and search list on macOS 14 to 26 without a prompt, and whether `SecItemAdd` from the ad-hoc signed app then writes there | Owner check on a disposable VM or throwaway user, never the owner's login keychain |
| 20 | `ManagedBackup` copies provider configs with Foundation's `.atomic` write and narrows the mode to 0600 only afterwards, with `try?` | `InstallerKit/ManagedBackup.swift:60-62` | The mode Foundation gives the file between rename and `setAttributes`, and whether the provider config directories are traversable by other accounts | Sandboxed test that watches the backup directory under `umask 022` and records every mode it sees; fix candidate: write the copy through `OwnerOnlyModes.write` |

The blocked unit concerns four GitHub settings: whether fork pull requests
receive `ANTHROPIC_API_KEY` in the `claude-review` job
(`.github/workflows/security.yml:480-502`), whether fork workflows need
approval, the tool policy of `anthropics/claude-code-security-review` at the
pinned SHA, and whether branch protection makes the security and governance
checks required.

## 6. Strengths already in place

| Area | Evidence |
| --- | --- |
| No dependencies | `Package.swift` declares none; Python scripts use only the standard library; lab and benchmark targets stay out of the shipped executables |
| No secrets in history | Pattern and file-type sweeps over sources, scripts, config, CI, tests and git history found only test dummies |
| Runtime posture | No ATS exception; the only entitlement is `com.apple.security.automation.apple-events` |
| Event socket | Created under `umask 0o077`, chmod 0600 before `listen`, 0700 state directory (`EventSocketServer.swift:145-161`); strict schema checks (`HookEventMapper.swift:483-682`) |
| Privacy boundary | `WireEvent` is built field by field; notification text is read only for classification; the relay sends or spools nothing else (`HookEventMapper.swift:80-144`, `Relay.swift:77-87`) |
| OAuth | 32-byte verifier, 16-byte state, S256, constant-time state compare, single-use listener on 127.0.0.1 (`OpenRouterPKCE.swift`, `OAuthLoopbackListener.swift`) |
| OTLP parser | Bounded varints and lengths, fixed nesting, bodies never read, exact-key attribute allowlist |
| Child processes | `ExecutableResolutionPolicy` vets owner and write bits; quota children run under `posix_spawn` with CLOEXEC defaults, own process group, output cap and TERM-then-KILL |
| Installer | Codex config writes (`config.toml`, `hooks.json`) create an owner-only temp file before the first byte and rename it into place, and every Codex reconcile that ends configured, unchanged or degraded repairs file and directory modes (since P1.2; backups excepted, see lead 20). Every other provider config write (Gemini, Qwen, Cursor, Muse, Antigravity, Grok, Kimi) goes through `OwnerOnlyModes.write` as well, which follows a link only to an owner-owned regular file and refuses any other target (`InstallerKit/OwnerOnlyModes.swift:59-102`). The Claude `settings.json` writer (`HookInstaller`, `StatusLineInstaller`) and the OpenCode plugin writer, whose files hold no AISM token, still write atomically and set mode 0600 afterwards, replacing a symlinked target rather than following it (`InstallerKit/HookInstaller.swift:534-535`, `InstallerKit/OpenCodePluginInstaller.swift:507-509`); only AISM-classified entries repaired, persisted opt-out re-read before every unattended write |
| Outbound URLs | Sign-in pages only from the static catalog, re-checked for https and exact host |
| Diagnostics | Allowlisted rows; home path, user name, e-mail, bearer tokens and long token runs redacted |
| Licensing | Ed25519 signature checked over raw bytes before JSON decoding; no key material in the repository |

## 7. Hardening roadmap

Impact tags follow the project's task list: **S** security or data loss,
**K** a user notices it in normal use, **R** a release is blocked or
misrepresented. Each step is its own fix task with tests; "done when" is the
measurable exit.

**Status 2026-11-10.** P0.1 to P0.4 and P1.1 to P1.3 are on `main` as
`a6d180d` (PR #73, CI green), each with a full green gate and red-first tests.
The commits in the table sit on `integrate/security-hardening`; PR #73
squashed them into `a6d180d`.
Two cold reviews and a closing review added the follow-ups below. The last
column holds the run-2 verdict on the step's lead (section 5, run-2 status):

| Step | Commit | Open after the commit | Run-2 |
| --- | --- | --- | --- |
| P0.1 | `cc7f166` | PreToolUse and Stop keep `allow`, which the repository reads as the neutral answer that defers to the default policy. StopFailure, PermissionRequest and every other event now answer `{}`. One Antigravity prompt on a real host is still open | Lead 1 open: the contract is paraphrased, not quoted |
| P0.2 | `4dbfb4f`, `307c7dc` | The owner check on macOS 14 and 26 | Lead 2 rejected; new lead 19 |
| P0.3 | `1079b7a`, `307c7dc` | None. The launcher takes only an existing absolute folder, so no `--` is needed | Lead 3 rejected |
| P0.4 | `dac4044` | The per-tester channel record in the beta log, and the `ANLEITUNG.md` inside the built beta ZIP | Lead 4 open: the messenger comparison is optional |
| P1.1 | `d45e602`, `c8c44bf` | None. The token file is created with mode 0600 before it holds the value | Lead 5 open: a crash-left block stays until a start whose unattended reconcile runs |
| P1.2 | `c6ac6ee`, `ea8f6de`, `9bfd017` | None. Writes go through a dotfile link to its target, owner-only, and a mode repair spends no write budget | Lead 6 rejected; new lead 20 |
| P1.3 | `b712d20`, `dcc62bd` | A local process that reconnects faster than the exporter can still crowd it out between two evictions; it never gets a request through without the token | Lead 7 rejected |
| Closing review | `e8c13f1` and the commit after it | `stop()` closes authenticated connections still in flight; `aism serve` withdraws block and token when its listener fails after ready; every start deletes a token file left by a crash before it binds (port `0`, a failed bind and the app with automatic setup off included), and its reconcile without a receiver takes the stale block out, because the state lock proves no live AISM holds them. Open: an app and an `aism serve` that share a provider home but not a state file are unsupported (two state files in one directory included); their removals are not told apart in the audit log | |

P1.4 to P1.7 and every P2 step stay open.

### P0: before the beta reaches more testers

| Step | Tag | Module | Change | Done when |
| --- | --- | --- | --- | --- |
| P0.1 | S | RelayKit | Stop answering `allow` for Antigravity. Emit the contract's neutral answer, or none, on every branch including parse failure | Antigravity's hook contract is cited in `docs/guides/provider-integrations.md`; an XCTest shows no positive decision for `ask_permission`, `ask_question`, Stop and a malformed payload |
| P0.2 | S | AccountKit | Never adopt a Keychain item AISM did not create: delete and re-add under an AISM-only access object, or verify the item's creator before `SecItemUpdate`; align the ADR-021 text, since `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` has no effect in the legacy keychain | A fake-store test with a pre-existing foreign item ends with an AISM-created item; owner check on macOS 14 and 26 records no silent reuse |
| P0.3 | S | AccessibilityKit, HookContract | Put `--` before the path in both editor launch paths and require an absolute, existing directory for `openInNewWindow`; enforce absolute standardized paths for `cwd` and `workspaceRoot` at the receiver | Argv test with an option-shaped path refuses or passes it after `--`; receiver test rejects a relative or dash-led path |
| P0.4 | S, R | release docs | Send the DMG hash over a second channel (messenger, phone or a published page) and correct the "travelled separately" claim in `friends-beta-plan-draft.md` | `colleague-beta-guide.md` step 2.4 names the independent channel; the beta log records it per tester. The full fix is Developer ID signing plus notarization |

### P1: OTLP token and status integrity

| Step | Tag | Module | Change | Done when |
| --- | --- | --- | --- | --- |
| P1.1 | S | InstallerKit, OTLPKit | Remove or disable the Codex `[otel]` block whenever no verified receiver is bound, clear `otlpInstallConfiguration` when the listener fails after ready, and rotate the token on bind failure and block removal | Temp-home tests for quit, `--otlp-port 0` and bind failure show no block; a rotation test shows the old token rejected |
| P1.2 | S | InstallerKit | Check and repair `config.toml` 0600 and `~/.codex` 0700 on every reconcile; surface a failed chmod in diagnostics | Temp-home test: external chmod, reconcile, modes restored |
| P1.3 | S, K | OTLPKit | Cap concurrent pre-auth connections and add a header deadline, matching the event socket; parse the header incrementally | Test holding connections past the cap sees them refused and idle ones closed after the deadline |
| P1.4 | K | OTLPKit | Decode fixed64 timestamps and clamp future stamps to `receivedAt` like `HookEventMapper`; fix the test helper named `fixed64Field` that emits a varint | Parser tests with real fixed64 input; reducer test where a hook Stop after a +299 s record wins |
| P1.5 | K | ServerKit, RelayKit | Route over-capacity connections to the spool path (or acknowledge delivery) and bound total connection lifetime, not only each read | 17-writer socket test loses no event; slow-peer test frees the slot after the deadline |
| P1.6 | K | SessionSourceKit, DomainCore | Clamp local-source `observedAt` to the scan time and give scanner events `receivedAt` = scan time, as `HookEventMapper` does for hooks; bound `TranscriptTail` stamps against now | Reducer test: a +1 h local event, then hook `sessionEnd` and `processMissing`, ends closed; scanner test shows `observedAt` never later than the scan |
| P1.7 | K | Persistence, DomainCore | On restore, clamp every ledger and binding `observedAt` to the load time in one step shared by `ServerHost` and `SessionStore.init`; let `FusionEngine` treat a slot stamped beyond the skew tolerance as unknown, as `Projections.swift:115` already does for background activity | Restore test with a +1 h slot projects stale and non-exact; a later hook Stop wins |

### P2: correctness and defence in depth

| Step | Tag | Module | Change | Done when |
| --- | --- | --- | --- | --- |
| P2.1 | K | RelayKit | Resolve Kimi client requests only from provider-to-client responses and agent requests only from client-to-provider responses; keep string and number ids distinct | Observer test with colliding ids emits no Stop |
| P2.2 | K | SessionSourceKit | Treat a Claude roster entry without `startedAt` as unbound (no process identity) | Roster test without the key yields no bound identity |
| P2.3 | K | AccessibilityKit | Do not fall back to the folder-name reconcile when the topmost window number is known but unregistered, and never overwrite an entry that holds a different live element | Registry test with a same-basename sibling returns no token |
| P2.4 | K | SessionSourceKit | Read Codex rollouts through `openRegularFileForReading` with `read(upToCount:)` off the main actor; cap the day-folder listing | FIFO and device-link tests return promptly |
| P2.5 | S, R | CI | Owner records the four GitHub settings of the blocked unit; pin the expected SHA-256 of gitleaks and osv-scanner in the workflow instead of fetching the checksum file from the same release; add `scripts/make-dmg.sh` to the sensitive-path gate; anchor the `.gitleaks.toml` allowlist `(?i)xxx+` to a placeholder shape; add `*.p8`, `*.mobileprovision`, `*.cer` and `*.keychain-db` to `.gitignore` (the PR gate already refuses them) | The settings are written down in `docs/release/`; the workflow diff is reviewed and green |
| P2.6 | S | DomainCore, RelayKit, Persistence | Add `O_NOFOLLOW` and a regular-file check to `TimingLog`, `EventSpool` and the state readers; cap spool reads before decoding | Symlink tests refuse each target |
| P2.7 | K | LicensingKit | Require a finite trial start not later than now before the day division | Test with `nan` and `-inf` returns an invalid trial instead of trapping |
| P2.8 | S | SessionSourceKit, HookContract | Reject session ids containing `/` or `..` before any path construction | Transcript-path test with such an id refuses |
| P2.9 | K | SessionSourceKit, UIModel | Bound Grok `rateLimitedAt` and usage `observedAt` with `QuotaClock.futureTolerance`, treat a future mark as not current, and keep an unstamped usage line out of the newest-session choice | Presenter and usage tests with future and missing stamps |
| P2.10 | K | SessionSourceKit | Take the Codex window instant only from the line's own timestamp, mirroring the plan path at `CodexLocalSource.swift:659` | Quota-file test with an unstamped rollout keeps the stamped reading |

The run's `REPORT.md` lists the remaining hunter hardening notes (about 90,
each with its source location) that are not on this roadmap.

## 8. Re-running the audit

1. Create the next `~/security-audit-skill/AISM/run-<n>/` and point the skill
   at the new source ref with the latest run as the prior run.
2. The skill carries every record of the prior run forward. A lead whose traced lines
   changed is revalidated; an unchanged one keeps its fingerprint, so a fix
   shows up as a rejected or confirmed record under the same id.
3. Run it on a host that can enforce memory, process and disk limits, with a
   loopback that the installed app does not hold. Only then can the local
   tests in section 5 run and turn leads into confirmed findings or
   rejections.
4. After each P0 or P1 fix, the lead's local test from section 5 belongs in
   the fix commit, so the re-run finds it covered.

### Run record

| Run | Date | Source ref | Scope | Agent runs | Units | Records |
| --- | --- | --- | --- | --- | --- | --- |
| run-1 | 2026-11-09 | `031b3ea` | full repository | 68 | 31: 16 covered, 14 candidate, 1 blocked | 18: 18 open, 0 rejected, 0 confirmed |
| run-2 | 2026-11-10 | `a6d180d` | `031b3ea..a6d180d` plus every run-1 record | 51 of 70 budgeted: 4 reconnaissance, 8 hunters, 2 coverage critics, 20 candidate verifiers, 17 Phase 5 record verifiers | 32: 16 candidate, 8 covered, 7 out of scope (run-1 covered, source unchanged), 1 blocked | 20: 16 open, 4 rejected, 0 confirmed |

Both runs ran source-only: the host could not enforce memory, process and disk
limits, and the installed app held the OTLP port. In run-2 the post-wave
critic and a distinct final-clean critic both found no further work after one
wave, and both list leads 2, 3, 6 and 7 as resolved. Phase 5 replaced five
records; four changed only wording or line numbers, and the one with a changed
root cause (lead 18, `CodexQuotaFile.tail`) was applied only after a second
fresh verifier confirmed it. Both validators pass. The repository gate on the
hardening head and the CI run on PR #73 count as owner-side evidence, not as
sandboxed reproductions. The run output lives outside the repository in
`~/security-audit-skill/AISM/run-2/`.
