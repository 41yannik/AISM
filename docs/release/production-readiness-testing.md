# Production readiness testing

How AISM is checked against the DevKit production-readiness catalog, which
evidence counts, and what a desk check cannot sign off.

Scope: this repository. The catalog lives outside it, under
`~/Developer/Anwendungen/Orchestrator/devkit/katalog`. The most recent verification run is
recorded in
[production-readiness-verification-2026-10-17.md](production-readiness-verification-2026-10-17.md).

## 1. What "production ready" means here

The catalog is the target state: 219 verifiable requirements in 33 domains,
each with an acceptance criterion, verification method, evidence type, and
check frequency, plus six hard gates. A gate hangs on an event, not on a date.
As long as the event has not occurred, the gate is dormant, and the
requirements behind it do not have to be met.

No gates are active for AISM today: no server component, no public
reachability, no second tenant, no paying customers, no store channel.

The three layers:

| Layer | File | Role |
|---|---|---|
| Target state | `devkit/katalog/` | the requirements and the six gates |
| Evidence register | `REIFEGRAD.md` | status, evidence, date per requirement |
| Procedure | this file | how checks are run, recorded, and repeated |

## 2. The rules for evidence

1. **Evidence without a date does not count.** Every row carries the date of
   the check, not the date of fulfillment.
2. **An anchor or no status.** "Fulfilled" needs a location: file and line, a
   section in a document, or a job name in a workflow. Without a location the
   status is open.
3. **Three status values.** `erfuellt`, `offen`, `nicht-anwendbar`. "Not
   applicable" needs a named reason that is documented in the repository or in
   the product description.
4. **An operator decision is not technical evidence.** A row that points to an
   operator decision stays open until the decision exists and is dated.
5. **No row is better than a wrong one.** If a requirement lies outside the
   recorded maturity level, no row is created. Make that visible instead of
   hiding it: a missing row cannot be told apart from "not checked".

## 3. What runs automatically

Wherever possible the check relies on machines. These controls run without
manual action:

| Control | Where | Fails on |
|---|---|---|
| Build without warnings and full suite | `ci.yml`, job `test`, and locally `.claude/test-command` | compiler warning, red test |
| Secret scan over the full history | `security.yml`, job `secrets` (gitleaks) | finding |
| Dependency scan | `security.yml`, job `dependencies` (osv-scanner) | finding, as soon as dependencies exist |
| Zero-dependency gate | `security.yml`, job `dependencies` | any `dependencies` entry in `Package.swift` |
| SAST | `security.yml`, job `sast` (Semgrep, `p/swift` plus `.semgrep/aism-swift.yml`) | rule finding at ERROR |
| Workflow hardening | `security.yml`, job `workflows` (zizmor, SHA pin, least privilege) | rule violation |
| Format and lint | `ci.yml`, step `Swift lint`, self-test `scripts/test-lint-swift.sh` | exit 2 or 3, rule findings still informational |
| PR governance | `pr-governance.yml`, job `governance` | unchecked boxes in the PR template |
| Completeness of the plan IDs | `ci.yml`, step `Prove readiness-plan ID collection is complete` | incomplete ID list once the DevKit checkout exists, skipped otherwise |
| Property tests | `Tests/` | violation: `NetworkBoundarySweepTests`, `NetworkBoundaryPinningTests`, `PrivacyLoggingSweepTests`, `ContentKeyReadSweepTests`, state format and migration tests |

The evidence status itself is measured, not estimated:

```sh
devkit reifegrad . --pruefen            # status against the catalog, writes nothing
devkit reifegrad .                      # extends REIFEGRAD.md, overwrites nothing
devkit regeln --domaene D13             # catalog texts of a domain or a prefix
```

## 4. A verification run, step by step

1. **Record the state.** Note commit and branch, plus every uncommitted change
   that could touch a checked requirement.
2. **Break the plan into IDs.** The plan lives in
   `devkit/katalog/90-minimal-baseline-und-roadmap.md`: six gates, three
   horizons, and the lists "do not build" and "when time is short". Every
   referenced ID belongs in the check, including those folded into ranges such
   as `BIL-001` through `BIL-007`. `scripts/collect-readiness-plan-ids.py`
   extracts them and places the catalog text next to each; the last run found
   130 IDs.
3. **Fetch the catalog text per ID.** `devkit regeln --domaene <Dxx|Präfix>` or
   directly from `devkit/katalog/katalog.json`.
4. **Applicability first.** Check the trigger, not the technical feasibility:
   are there payments, a store channel, a second tenant, a web frontend, a
   language model in the product, an enterprise inquiry? The answer decides
   between "not applicable" and "open".
5. **Find the evidence and tick it off.** One location per applicable
   requirement. If the existing evidence falls short, the status is open, and
   the finding names the gap.
6. **Check the counters.** `devkit reifegrad . --pruefen` shows the gate status.
   A gate counter below full coverage usually means "row missing", not "defect".
   Report the two separately.
7. **Write the report.** One document under `docs/release/` with the state,
   method, gate result, the horizons, the table per ID, the corrected rows, and
   the open points, split into technical and operator decision.
8. **Update the register.** Correct outdated rows in `REIFEGRAD.md` with date
   and evidence, and create missing rows for gate-relevant IDs. The file is
   extended, never overwritten; statuses set by hand stay.

## 5. Where the desk check ends

This evidence needs a real system. A desk verification run must not report it
as done:

- real provider, accessibility, and system matrix, including macOS 14.x (real-system
  checks exist only for macOS 26, from before the v0.1 build): [real-system-test-runbook.md](real-system-test-runbook.md)
- first launch and setup on a real device: [onboarding-manual-check.md](onboarding-manual-check.md)
- signing, notarization, and the packaged first launch: [release-checklist.md](release-checklist.md)
- network boundary on the signed bundle: an `lsof` or `tcpdump` capture would be
  stronger than the static tests that serve as evidence today
- rollback after a release (`CIC-005`): the path is documented, but it has never
  been exercised

## 6. Rules for every verification run

- Checking is read-only. A verification run changes no source code, no test, no
  workflow, and no gate configuration.
- No prompts, responses, captured window titles, personal paths, credentials,
  or signing material in a report.
- No app launch against the real provider configuration. Manual runs are
  isolated through `--socket`, `--provider-home`, `--preferences-file`, and a
  `HOME` in the temp directory (AGENTS.md, limits for worker sessions).
- The evidence from earlier runs keeps its numbers. New numbers get their own
  row with their own date instead of overwriting the old one.

## 7. Frequency

| Occasion | Scope |
|---|---|
| every PR | the machine controls from section 3 |
| every release candidate | `devkit reifegrad . --pruefen` plus the rows of the active gates |
| a gate trigger occurs | all IDs of that gate, in full, with date |
| maturity level change (L1 to L2) | all IDs of the new level, including those not recorded until then |
| twice a year without occasion | re-read the evidence that is older than the latest commits touching it |
