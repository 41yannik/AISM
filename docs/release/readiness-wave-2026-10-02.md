# Readiness wave 2026-10-02

Status: committed on 2026-10-03 (`8b8463e`, `5d86a27`) after the
Orchestrator path (review record, gate, commit) and carried by
`release/2026-10-03`. The authoritative test count lives only in
[current-technical-baseline.md](current-technical-baseline.md).

Owner goal: every function, control and view has a test and a check, the
DevKit security rules are applied, a security check suite runs on every PR,
and AISM stays reliable on 100+ independent Macs.

Reading of "100+ users": 100+ people run their own local copy. A central
platform (accounts, sync, telemetry, online licence checks) would break
AGENTS.md rule 2 and needs an ADR first. The planned periodic online licence
validation in legal-approvals.md is such a case.

## Packages

| Package | Result | Evidence |
|---|---|---|
| Packaging on Swift 6.4 | `scripts/package-app.sh` builds every arch in one `swift build` and takes binaries and the resource bundle from `--show-bin-path` | real universal package run, `lipo -info` per arch, `verify-installed-build.sh`; `test-package-app-dirty-guard.sh` fails on a missing slice and on a hard-coded `.build/` path |
| SEC-1 security PR suite | osv-scanner checksum, zero-dependency guard, `semgrep p/swift`, zizmor hash-pin policy (`.github/zizmor.yml`), secrets and signing-reference audit, signing-material block, `Security review:` line for entitlement and distribution-script changes, job-level PR write permission | `zizmor --persona=pedantic` 0 findings; local guard harness 34/34 incl. failing cases |
| SEC-2 boundary sweeps | `PrivacyLoggingSweepTests`, `ContentKeyReadSweepTests`, R9 pins (symlink-following reads, file reads outside `LocalFileSystem`, shell `-c`, AppleScript), ATS test | every sweep has a mutated-copy test; exact per-file budgets with reasons |
| T1 control inventory | `ControlRecorder`, `PanelButton`/`PanelIconButton`/`.recordedGesture`, `ControlCatalog` (UIModel), inventory checklist whose `verify()` fails for any rendered but unexercised or uncatalogued control | AppKitUI-wide scan for plain controls and unrecorded tap gestures and context menus |
| T2 menu bar, hotkey, windows | status item menu, Carbon hotkey (skips loudly if refused), panel, onboarding and diagnostics window lifecycles | 27 tests |
| T3 settings and onboarding | transient states (cancel during sign-in, recording, sign-out in flight), real SwiftUI alert confirmations, typed-key save, provider CLI output never reaches status messages, exact Localizable key sets | 15 tests; 11 dead keys removed |
| T4 `aism doctor` | read-only self-check with typed reasons, JSON schema 1, exit 0 only when all checks pass; opt-out and pending consent are decisions, not faults | tree hash before and after is identical; privacy test with planted secrets |
| SCL-B session cap | one cap (2048) for writer and loader; eviction ended, then stale, never live; the loader repairs instead of quarantining everything; honest recovery text | round trips at 2047, 2048 and 2049 |
| SCL-C migration and downgrade | frozen synthetic fixtures V1 to V7, migration matrix, newer-schema file moved aside byte-identical as `state.newer-schema-*.json`, backups pruned to the newest 5 per kind | hash checks; pruning never touches the live file, symlinks or foreign files |
| SCL-D support and OTLP | redacted, allowlisted diagnostics export (copy, save); OTLP receiver authenticates from the headers before any body byte, constant-time token compare, 431/411/413, duplicate `Content-Length` rejected | planted-secret export test; raw-socket receiver tests |
| T5 CI wiring | acceptance-harness pytest and `test-source-state.sh` in CI, register checked against real test methods, view-state matrix | see the T5 report |

Every package was reviewed by a session other than its author (MiMo Code or a
Claude worker). Findings that changed code are listed in the Orchestrator
ledger; overruled findings are noted there with the reason.

## Residual risks

- CI behaviour of the new workflow steps and of multi-arch packaging on the
  runner's Swift 6.3.3 is unverified until the first CI run.
- The OTLP receiver keeps its fixed port 43183; two macOS users logged in at
  once collide (channel lost, no cross-user injection). A per-user port needs
  a migration of the written Codex configuration.
- The x86_64 slice has never run on Intel hardware.
- MiMo's `--provider xiaomi` sign-in path and the settings-window return after
  a browser sign-in need the owner's live check.
- Lexical sweeps cannot follow a sensitive value bound to an innocent name.

## Owner decisions

1. Confirm the reading "100+ local installs, no central platform".
2. Developer ID, notarisation and stapling: who and when.
3. Public support and security contact (needed for `SECURITY.md`).
4. Lint route: narrow swift-format rule set (recommended) or SwiftLint.
5. Update path: Homebrew cask plus ZIP (recommended).
6. Keep Intel (x86_64) and the macOS 14 floor.
7. English UI.
8. Repository settings: `Docs` as a required check, require SHA pinning.
9. Per-user OTLP port with a configuration migration.
10. REIFEGRAD flips proposed in
    reifegrad-decision-proposals.md
    (CRY-004, SUP-006 and the earlier rows).
