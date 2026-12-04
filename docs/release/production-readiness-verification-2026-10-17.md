# Production-readiness verification against the DevKit catalog, as of 2026-10-17

Verified state: `9ea6908` on `feat/cursor-muse-gemini-antigravity`, plus an
uncommitted onboarding fix that touches no verified requirement.
The verification covered the plan
`devkit/katalog/90-minimal-baseline-und-roadmap.md` (six hard gates, three
roadmap horizons, anti-over-engineering list, time-pressure list) against the
requirements in `devkit/katalog/katalog.json` (219 rows) and against the app.

The verification is a desk check of the evidence: source code, tests,
workflows, runbooks, and operating decisions. It is not a real acceptance on a
device. What only a real system can sign off is listed in section 10.

## 1. Result in numbers

| Metric | Value |
|---|---|
| Requirements in the catalog | 219 |
| IDs referenced in the plan | 130 |
| of which fulfilled | 28 |
| of which open | 32 |
| of which not applicable to AISM | 70 |
| Rows in `REIFEGRAD.md` before the verification | 96 |
| Rows in `REIFEGRAD.md` after the verification | 96 (three corrected, see section 7) |
| Plan IDs without any row in `REIFEGRAD.md` | 68 |
| Active gates | none; L1 reached |
| `devkit reifegrad . --pruefen` | L1, 39 fulfilled, 8 open, 49 not applicable (38/8/50 before the three corrections in section 7) |

The 70 not applicable IDs fall almost entirely into eight topic areas that
AISM does not have: tenants and row-level security, its own user accounts and
auth tokens, publicly reachable HTTP, payments and billing, store publication,
a web frontend, a language model in the product, and enterprise procurement.
Section 6 gives the reason for every single row.

## 2. Method and reproduction

Six verification passes each held one block of requirements against the tree,
with every finding tied to a file and line, a document section, or a CI job
name. I then re-read five load-bearing findings myself (OpenCode SQL access,
Semgrep Swift rules, Swift lint gate, bundling of Dependabot and Renovate,
deletion path in `Persistence`). Every "fulfilled" statement in section 6
needs an anchor; where none was found, the status is open.

The verification is reproducible with:

```sh
devkit reifegrad . --pruefen              # evidence status against the catalog
devkit regeln --domaene D13               # catalog texts of a domain
scripts/collect-readiness-plan-ids.py     # plan IDs and catalog texts as an extract
```

`collect-readiness-plan-ids.py` breaks the plan into its 130 IDs and writes
one JSON line per ID with requirement, acceptance, verification method,
evidence, and frequency. The plan stays the source; the script only reads it
and writes into an output directory, never into the repository.
`scripts/test-collect-readiness-plan-ids.sh` checks the contract (130 IDs, a
sample from each section, no silent short run) and runs in the CI job `test`;
without a DevKit checkout it skips.

## 3. The six hard gates

The gates hang on the event, not on the date. For AISM **no gates are active**
today, because none of the triggers has occurred.

| Gate | Trigger | Status | What is missing |
|---|---|---|---|
| 1 | first real personal data | 9/10 | `PRV-001` record of processing activities, with the operator |
| 2 | public reachability | 14/15 | `LEG-002` privacy policy, with the operator, at the latest before the first public download |
| 3 | second tenant | 5/7 | `TST-006` and `AI-009` have no row; both are not applicable to AISM and need a row, not work |
| 4 | AI features on customer data | 9/10 | `PRV-011` has no row; not applicable today, becomes live once ADR-023 is built |
| 5 | paying customers | 5/18 | 12 of the 18 IDs have no row, `PRV-003` (reporting path) is open. No trigger, because the beta is free |
| 6 | store publication | 1/7 | 6 of the 7 IDs have no row. Two macOS analogies among them are already fulfilled (`MOB-002`, `MOB-007`), `MOB-004` stays structurally open |

Two gates are therefore one step from "passed" in substance, both times for an
operator reason, not a technical one. Gate 5 and Gate 6 only look weak because
their IDs lie outside L0/L1 and therefore have no row (section 8).

## 4. The prioritized plan in three horizons

### Immediately (blocks production)

| No. | IDs | Status |
|---|---|---|
| 1 | `IAM-003` `ARC-004` | not applicable, no tenant, no database server |
| 2 | `IAM-004` `IAM-007` | not applicable, no server-side object, no incoming auth token |
| 3 | `CRY-001` `CRY-002` `CRY-007` | fulfilled |
| 4 | `SUP-004` `SUP-005` | fulfilled, all 13 `uses:` references SHA-pinned, least privilege set |
| 5 | `BCP-002` | not applicable by operator decision 2026-10-10, replaced by two state tests |
| 6 | `PRV-005` | not applicable, no web frontend |
| 7 | `AI-004` `FIN-003` | not applicable, no language model in the product |

The immediate block is fully worked off: five rows fulfilled, eight not
applicable. The one operator row among them is `BCP-002`. I record two
qualifications because they appear in the table as "fulfilled" and that
sounds too strong:

- `CRY-002`: The push protection is a local Git hook (lefthook pre-push). It
  catches commits made with `git commit --no-verify`, while `git push
  --no-verify` skips the pre-push hook. The server-side protection is the
  gitleaks required check recorded under `CIC-001`.
- `SUP-002`: The dependency scan is skipped without a lockfile and never runs
  at zero dependencies. The load-bearing gate is the step "Require zero
  third-party Swift dependencies", not the scanner.

### 30 days

The block is mostly done: web security does not apply at all or exists as
input validation (`SEC-004`), cryptography and log hygiene are evidenced
(`CRY-004`, `CRY-006`), basic AI safeguards do not apply, pipeline gates run
(`CIC-001`, `TST-003`, `SUP-002`, `SUP-004`), visibility exists as a local
analogue (`OBS-001` through `OBS-004`), `REL-001` is fulfilled, `DAT-001` and
`DAT-005` are evidenced, `PRV-009` is evidenced.

Open from this block:

| ID | Gap |
|---|---|
| `TST-004` | SAST runs and blocks; the lint half is built, but rule findings deliberately do not block yet (`.github/workflows/ci.yml:82-88`) |
| `REL-002` | Retry with backoff exists only for local persistence, without jitter; the status poll is a fixed 30-second loop without a budget |
| `PRV-001` `PRV-003` `LEG-002` | Operator: record of processing activities, reporting process, privacy policy |
| `FIN-001` | no cost alert for the CI minutes of the private repo, which have already failed once at a spending limit |

### 90 days (operation under sustained load)

This is where the real work lies: of 52 IDs, 20 are open, 26 not applicable,
and 6 fulfilled.

- **Test coverage**: `TST-001` through `TST-003` fulfilled, `TST-005` open
  (no load test against peak load), `TST-007` open (replay idempotency
  evidenced, the signature half has no counterpart), `TST-006` not applicable.
- **Release discipline**: `CIC-005` open, the rollback path is documented but
  never exercised. `CIC-006` open, the operator chose the manual release.
- **Resilience**: `REL-008` fulfilled (512-ID deduplication turns replays into
  a no-op), `REL-001` and `REL-004` done, `REL-002`, `REL-003`, `REL-005`,
  `REL-007` open. The error-strategy section in
  `docs/architecture/ipc-and-privacy.md` predates ADR-021 and does not list the
  quota boundary.
- **Observability**: `OBS-001` through `OBS-004` fulfilled, `OBS-005` through
  `OBS-008` not applicable. AISM has no SLI, no alert rules, no message-age
  monitoring, and no consumption metric.
- **Performance**: `PRF-001`, `PRF-002`, `PRF-003` not applicable, `PRF-005`
  fulfilled, but measured on 2026-08-16. The measurement predates the hook,
  Cursor, Antigravity, and Muse work since then and should be repeated on HEAD.
- **Data protection rights**: `PRV-006` open (no access and export procedure),
  `PRV-007` open (deletion path does not cover all storage locations),
  `PRV-008` open (TOMs only as an unreviewed draft).
- **Operations**: `OPS-001`, `OPS-003`, `OPS-004` open, there is no incident
  process, no communication channel, and no incident archive. `DOC-004` open,
  of the five most frequent disruptions only key rotation is a standing
  runbook.
- **Abuse, security maturity, frontend**: `SEC-009` is fulfilled but had no
  row. `SEC-010`, `SUP-003`, `SUP-007` stay open; `ABU-001` through `ABU-006`
  and `FE-001` through `FE-003` drop out because there is neither registration
  nor a web interface.
- **Accessibility**: `A11Y-003` fulfilled (contrast lower bounds measured in
  the Stilbook, "distinguishable without color" evidenced by two tests),
  `A11Y-001`, `A11Y-002`, `A11Y-004`, and `A11Y-005` open. The caveat "if BFSG
  applies" is an open classification question, not a technical one.

### Later (only with a trigger)

`ENT-*`, `MOB-*`, `SUP-008`, `VND-002`, `LEG-007` stay on hold. No trigger has
occurred: no enterprise inquiry, no store publication, no customer mandate.
`VND-002` becomes due only at L3.

## 5. Anti-over-engineering and time-pressure list

The "do not build" list fits AISM without deviation: no Kubernetes, no
microservice, no database per tenant, no own model hosting, no vector store, no
own OAuth server, no consent tool, no feature-flag system, no self-hosted
observability stack, no multi-region active-active, no own WAF, no chaos
platform. Almost all of it drops out for AISM simply because there is no server
component.

The time-pressure list (one day, three days, one week) is worked off for AISM
except for two points: `SUP-004` is fulfilled, `FIN-001` open, `IAM-003` drops
out. Anyone who goes through it again loses no time.

## 6. Evidence per ID

Legend: **applies** = the requirement applies to AISM. Status: erfuellt, offen,
nicht-anwendbar. Every fulfilled entry names the anchor.

### SEC, CRY, SUP

| ID | applies | Status | Anchor | Finding |
|---|---|---|---|---|
| SEC-001 | no | nicht-anwendbar | OTLPHTTPReceiver.swift:86,97 | loopback HTTP only, no HTTPS response producer |
| SEC-002 | no | nicht-anwendbar | no WKWebView/HTML in Sources | no HTML context, CSP without a target |
| SEC-003 | no | nicht-anwendbar | as SEC-002 | no browser-readable responses |
| SEC-004 | yes | erfuellt | HookEventMapper.swift:66-120, 436-560; HookContractTests.swift:454-700 | both ingestion paths validate against an explicit schema |
| SEC-005 | no | nicht-anwendbar | no HTML rendering | outputs reach no HTML context |
| SEC-006 | yes | erfuellt | OpenCodeSessionLabelReader.swift:49,56,65 | real SQLite query, parameterized and read-only; the old row was wrong |
| SEC-008 | no | nicht-anwendbar | loopback socket and OTLP only | no browser-reachable origin |
| SEC-009 | yes | erfuellt | security.yml:243-275, 320-325; .semgrep/aism-swift.yml | SAST runs per PR and fails the build; had no row |
| SEC-010 | yes | offen | no pentest report in docs/ | OWASP pentest missing, no substitute by self-review |
| CRY-001 | yes | erfuellt | security.yml:42-69; .gitleaks-baseline.json; secret-rotation-runbook.md | no production secret, one documented test key |
| CRY-002 | yes | erfuellt | lefthook.yml:4-12; installed hooks; secret-rotation-runbook.md; security.yml (gitleaks, required check, CIC-001) | local pre-push hook evidenced; it catches `git commit --no-verify` commits, while `git push --no-verify` skips the pre-push hook; server-side protection is the gitleaks required check under CIC-001 |
| CRY-003 | no | nicht-anwendbar | AccountSecretStore.swift:71,117 | no own password storage |
| CRY-004 | yes | erfuellt | AccountBalanceClient.swift:69-82; NetworkBoundaryPinningTests | HTTPS only, host allowlist, standard port, no URL credentials; a TLS scan report is missing |
| CRY-006 | yes | erfuellt | DiagnosticsExport.swift:72,115-129; DiagnosticsExportTests | no loggers, central redaction, structurally field-free content |
| CRY-007 | yes | erfuellt | Package.swift without third-party dependencies; AccountSecretStore.swift:117; NetworkBoundarySweepTests | no key in the bundle |
| SUP-002 | yes | erfuellt | security.yml:19-26, 71-241, 145-202 | scan wired per PR, never runs without dependencies; the load-bearing gate is the zero-dependency step |
| SUP-003 | yes | offen | no SBOM generator in the repo; release-checklist.md:27 | no SBOM |
| SUP-004 | yes | erfuellt | 13 `uses:` occurrences (5 actions) all with 40-hex SHA; zizmor.yml:6-9 | fully pinned and additionally enforced |
| SUP-005 | yes | erfuellt | ci.yml:34-35; docs.yml:15-16; pr-governance.yml:14-15; security.yml:28-29, 345-424 | least privilege set; only the OIDC clause is moot |
| SUP-007 | yes | offen | .github/dependabot.yml; renovate.json | two bot configurations, no deadline for critical CVEs |
| SUP-008 | yes | offen | no slsa/sigstore hit; scripts/verify-installed-build.sh | no provenance, no signed artifacts, signing deferred |

### TST, CIC, ENV, PLT, VND

| ID | applies | Status | Anchor | Finding |
|---|---|---|---|---|
| TST-001 | yes | erfuellt | docs/release/cli-ipc-test-coverage.md; CLIEndToEndTests.swift | success and failure per CLI and IPC path; three paths can only be signed off on a real AX system |
| TST-002 | yes | erfuellt | PersistenceTests.swift:5-20 | check against real temp state files instead of mocks, the Postgres picture is an analogy |
| TST-003 | yes | erfuellt | ci.yml job "Tests"; .claude/test-command | a red run blocks commit and merge |
| TST-004 | yes | offen | security.yml SAST blocking; ci.yml:82-88 | SAST for Swift present and blocking, rule findings of the lint half still informational |
| TST-005 | yes | offen | performance-2026-08-16.md | p95 target not missed, but no load test against peak load |
| TST-006 | no | nicht-anwendbar | devkit-kontext.md:44 | no tenant, no cross-tenant test possible; had no row |
| TST-007 | yes | offen | SpoolDrainer.swift:13-14; SpoolDrainerTests.swift:97 | replay idempotency evidenced, signature verification without counterpart |
| CIC-001 | yes | erfuellt | security.yml jobs secrets, dependencies, sast; CONTRIBUTING.md:57 | three scans per PR, required checks |
| CIC-004 | no | nicht-anwendbar | devkit-kontext.md:26,90 | no cloud backend, nothing to roll out in stages |
| CIC-005 | yes | offen | install-update-uninstall.md, section Downgrade | rollback documented, never exercised, no drill evidence with duration |
| CIC-006 | yes | offen | reifegrad-decision-overview-2026-10-10.md, CIC-006 | operator decision option b, manual release; no pipeline deployment |
| ENV-002 | no | nicht-anwendbar | devkit-kontext.md:91; AGENTS.md:99-119 | no production environment to mirror; had no row |
| ENV-003 | yes | nicht-anwendbar | REIFEGRAD.md:73; AGENTS.md:101-119 | no production dataset is copied, manual runs are isolated |
| PLT-001 | yes | offen | AppDelegate.swift:362; roadmap.md:134 | no kill switch for critical functions, only a developer toggle |
| VND-002 | yes | offen | dependency-and-brand-inventory.md:55; devkit-kontext.md:110 | no concentration analysis of the six quota hosts, due only at L3 |

### REL, OBS, OPS, DOC, PRF

| ID | applies | Status | Anchor | Finding |
|---|---|---|---|---|
| REL-001 | yes | erfuellt | AccountBalanceClient.swift:121,133; HealthProbe.swift:63,78; EventSocketServer.swift:105 | every network and IPC target has an explicit timeout |
| REL-002 | yes | offen | SessionStore.swift:78-79,296-300; AccountsModel.swift:485-500 | backoff without jitter, network retry as a fixed single loop without a budget |
| REL-003 | yes | offen | ipc-and-privacy.md:138-146 | error strategy predates ADR-021 and does not list the quota boundary |
| REL-004 | yes | nicht-anwendbar | SpoolDrainer.swift:44-63 | no broker, no DLQ; the "load threshold" trigger is not reached |
| REL-005 | yes | offen | ipc-and-privacy.md:126-136; AccountsModelTests.swift:370,541,927 | degradation tabulated and the quota outage tested, ADR-021 row and per-service outage drill missing |
| REL-007 | yes | offen | real-system-test-runbook.md | no scheduled fault-injection drill |
| REL-008 | yes | erfuellt | Reducer.swift:20-23; Model.swift:54; SpoolDrainer.swift:13-16 | the 512-ID window turns replays into a no-op |
| OBS-001 | yes | erfuellt | structured-log-analog.md:11-27 | recognized analogue: V3 ledger plus HealthSnapshot, no JSON log with correlation ID |
| OBS-002 | yes | erfuellt | HookEventMapper.swift:102-104; DiagnosticsExport.swift:115-131; DiagnosticsExportTests | redaction structural and central, with tests |
| OBS-003 | yes | nicht-anwendbar | AppModel.swift:986; DiagnosticsExport.swift:33-70 | cloud error tracker contradicts the privacy boundary; local analogue without alerting |
| OBS-004 | yes | erfuellt | HealthProbe.swift:56-155; HealthSnapshot.swift:33-58; DoctorReport.swift | socket probe with deadline, self-test, `aism doctor` |
| OBS-005 | yes | nicht-anwendbar | devkit-kontext.md:33; performance-2026-08-16.md:27 | no online SLO, a local performance target instead |
| OBS-006 | yes | nicht-anwendbar | no alert rules present | no alert engine |
| OBS-007 | yes | nicht-anwendbar | HostPumps.swift:12,26,92 | message age is not monitored; had no row |
| OBS-008 | yes | nicht-anwendbar | UsageLedger.swift:10-27 | no consumption metric per tenant or function |
| OPS-001 | yes | offen | friends-beta-plan-draft.md:157; incident-2026-10-01-relay-target-deleted.md | no incident process with severity levels and escalation |
| OPS-003 | yes | offen | friends-beta-plan-draft.md:178 | communication channel left open |
| OPS-004 | yes | offen | incident-2026-10-01-relay-target-deleted.md | one postmortem in the target format exists, without severity level and without an archive it cannot be shown repeatably |
| DOC-004 | yes | offen | secret-rotation-runbook.md; breach-response-runbook-draft.md; install-update-uninstall.md:68-84 | only key rotation is a standing runbook; rollback and deletion request have no file |
| PRF-001 | no | nicht-anwendbar | REIFEGRAD.md:79 | no DB pool; idle CPU and RSS are measured locally |
| PRF-002 | no | nicht-anwendbar | REIFEGRAD.md:80 | no SQL, no N+1 |
| PRF-003 | no | nicht-anwendbar | no database access in the source | no tables, no indexes |
| PRF-005 | yes | erfuellt | performance-2026-08-16.md:17-28 | p95 64,7 ms against a target of 500 ms, measured on 2026-08-16, older than the most recent commits |

### PRV, LEG, DAT, BCP

| ID | applies | Status | Anchor | Finding |
|---|---|---|---|---|
| PRV-001 | yes | offen | processing-record-draft.md:3-5,54,126 | record is a draft, legal basis and controller are operator fields |
| PRV-002 | no | nicht-anwendbar | REIFEGRAD.md:86; processing-record-draft.md:121,150 | no subprocessor today; becomes applicable with website hosting or a beta channel |
| PRV-003 | yes | offen | breach-response-runbook-draft.md:3-5,169-186 | runbook is a draft, roles and supervisory authority are operator fields |
| PRV-004 | no | nicht-anwendbar | AccountBalanceClient.swift:9-11,69-72 | no language model call, only the user key to documented endpoints |
| PRV-005 | no | nicht-anwendbar | REIFEGRAD.md:89; processing-record-draft.md:325-388 | no web frontend; § 25 TDDDG stays a check item for the download page and quota retrieval |
| PRV-006 | yes | offen | no access and export path found | no data subject export, no process documentation, no test; had no row |
| PRV-007 | yes | offen | FileStateStore.swift:248-283; data-inventory.md:126-129 | deletion path covers state, sidecars, four diagnostics files, and spool, not `panel-position.json`, the subscription window file, keychain, hook configuration with backups, and timing log |
| PRV-008 | yes | offen | processing-record-draft.md:156-170 | TOM table only as an unreviewed draft, no standalone document |
| PRV-009 | yes | erfuellt | data-inventory.md:19-45,68-70,137 | field-purpose mapping complete, evidenced with tests |
| PRV-011 | no | nicht-anwendbar | devkit-kontext.md:29,126; adr-023:3-5 | no AI system; with ADR-023 option B built, a dated classification becomes due; had no row |
| LEG-001 | no | nicht-anwendbar | REIFEGRAD.md:91; website-legal-pack-draft.md:8-9,15 | no public offering, public download is NO-GO |
| LEG-002 | yes | offen | legal-approvals.md:14; website-legal-pack-draft.md:16 | bundled drafts only, no published policy |
| LEG-003 | no | nicht-anwendbar | legal-approvals.md:3-6,17 | free beta without payments and without acceptance of terms |
| LEG-005 | no | nicht-anwendbar | legal-approvals.md:17 | no order process and no price display |
| LEG-007 | yes | offen | no CRA document in the repo | no dated CRA classification, SHOULD L3 |
| DAT-001 | yes | erfuellt | StateMigrator.swift:65-104; Model.swift:53; SchemaFixtureMatrixTests.swift:74; ci.yml:136 | migration versioned, repeatable, in the CI test job |
| DAT-002 | no | nicht-anwendbar | reifegrad-decision-overview-2026-10-10.md:52-74 | operator decision position C, still no server and no database in the code |
| DAT-005 | yes | erfuellt | SessionStore.swift:33,154,171,338; HostPumps.swift:25,89 | 24 h deadline documented and enforced automatically |
| BCP-002 | no | nicht-anwendbar | reifegrad-decision-overview-2026-10-10.md:64-67; SessionStoreTests.swift:833,847 | operator decision replaces the restore drill with two state tests |

### ARC, API, IAM, AI, FIN

| ID | applies | Status | Anchor | Finding |
|---|---|---|---|---|
| ARC-004 | no | nicht-anwendbar | devkit-kontext.md:81; FileStateStore.swift | no `tenant_id`, no database server |
| ARC-005 | yes | erfuellt | adr-009, decisions 1 to 5; devkit-kontext.md:52 | one deploy unit, but the evidence row names no ADR |
| API-004 | no | nicht-anwendbar | NetworkBoundarySweepTests.swift:24-56; OTLPHTTPReceiver.swift:214-217 | no incoming webhook; the only inbound checks an AISM-owned token |
| API-005 | no | nicht-anwendbar | SpoolDrainer.swift:13-16; LocalStoreFusionTests.swift:650 | without webhooks no event ID deduplication needed; the spool replay is idempotent |
| API-007 | no | nicht-anwendbar | NetworkBoundarySweepTests; EventSocketServer.swift:155; ServerHost.swift:195 | no publicly reachable route; permissions 0600 in 0700 and a 1 MiB cap are the local substitute |
| IAM-001 | no | nicht-anwendbar | devkit-kontext.md:84; no JWT or password code | no own login, provider keys live locally in the keychain |
| IAM-003 | no | nicht-anwendbar | no Postgres; OpenCodeSessionLabelReader.swift:49 | no tenant-scoped tables |
| IAM-004 | no | nicht-anwendbar | EventSocketServer.swift:155; ServerHost.swift:195-206 | no server-side user object, access only through file and socket permissions |
| IAM-007 | no | nicht-anwendbar | no JWKS code; OTLPHTTPReceiver.swift:216,268 | no incoming auth tokens, only a locally generated bearer token without a signature |
| AI-001 | no | nicht-anwendbar | NetworkBoundaryPinningTests.swift:43-61; Package.swift | no model SDK; launched provider processes read version, status, and quota |
| AI-002 | no | nicht-anwendbar | HookEventMapper.swift:102; adr-023:5 | no prompt channel, the injection surface only arises with ADR-023 |
| AI-003 | no | nicht-anwendbar | no model call in Sources | no model output reaches a sink |
| AI-004 | no | nicht-anwendbar | ADR-021 Amendment 2026-10-07, section Bounded | no server-side token or cost path |
| AI-005 | no | nicht-anwendbar | ipc-and-privacy.md:150; ADR-021, decisions 3 and 4 | only the own key goes to the endpoints, no content |
| AI-009 | no | nicht-anwendbar | no vector or embedding code | no RAG, no tenant; had no row |
| AI-010 | no | nicht-anwendbar | ADR-021 Amendment 2026-10-07 | no LLM client; the provider reads fall back to local sources in a defined way |
| FIN-001 | yes | offen | as-is-2026-09-23/readiness.md:179 | it does not apply in the product path, but the CI minutes of the private repo are usage-dependent and without an alert; the old row was "nicht-anwendbar" |
| FIN-003 | no | nicht-anwendbar | devkit-kontext.md:88,126 | no language model, no tenants |

### BIL, ABU, MOB, ENT, FE

| ID | applies | Status | Anchor | Finding |
|---|---|---|---|---|
| BIL-001 | no | nicht-anwendbar | no payment provider in the source; ADR-009 section 5 | no payment webhook, trigger has not occurred |
| BIL-002 | no | nicht-anwendbar | devkit-kontext.md sections 1 and 5 | no subscription, no provider state |
| BIL-003 | no | nicht-anwendbar | no lockout or dunning logic in Sources | no payment failure logic |
| BIL-004 | no | nicht-anwendbar | no tariff or plan logic | no tariff changes |
| BIL-005 | no | nicht-anwendbar | data-inventory.md:38 | no invoicing |
| BIL-006 | no | nicht-anwendbar | REIFEGRAD.md:105; no card data field | no card data in the system |
| BIL-007 | no | nicht-anwendbar | ADR-009 sections 4 and 5; known-limitations.md:215 | no trial, no cancellation path |
| ABU-001 | no | nicht-anwendbar | EventSocketServer.swift:14 | no public endpoint, no user concept |
| ABU-002 | no | nicht-anwendbar | devkit-kontext.md A-AISM-02 | no registration |
| ABU-003 | no | nicht-anwendbar | devkit-kontext.md sections 1 and 4 | no login to protect |
| ABU-006 | no | nicht-anwendbar | no plan or seat logic | no server-side plan limits |
| MOB-001 | no | nicht-anwendbar | devkit-kontext.md section 4 D17; ADR-009 section 2 | no store archive, no privacy manifest needed; reassessed on a channel change |
| MOB-002 | yes | erfuellt | data-inventory.md:37; AccountBalanceClient.swift:91 | no key or privileged endpoint in the bundle |
| MOB-003 | no | nicht-anwendbar | devkit-kontext.md sections 1 and 3 | without a server no attestation verification point |
| MOB-004 | yes | offen | Package.swift:12; release-checklist.md:32 | macOS 14 as the lower bound is declared and tested, an enforceable minimum-version gate is missing without a server and stays structurally open |
| MOB-005 | no | nicht-anwendbar | AGENTS.md rule 2; friends-beta-plan-draft.md:49-54 | cloud crash reporting would violate the privacy boundary |
| MOB-006 | no | nicht-anwendbar | ADR-009 sections 5 and 25 | no store submission |
| MOB-007 | yes | erfuellt | AccountSecretStore.swift:183; data-inventory.md:28,37-38 | key in the keychain with `AfterFirstUnlockThisDeviceOnly`, labels never persisted |
| ENT-001 | no | nicht-anwendbar | devkit-kontext.md section 4 D32 | no enterprise buyer, no IdP |
| ENT-002 | no | nicht-anwendbar | no accounts, no SCIM | nothing to provision |
| ENT-003 | no | nicht-anwendbar | devkit-kontext.md section 4 D28; data-inventory.md:43 | no support access to third-party data |
| ENT-004 | no | nicht-anwendbar | data-inventory.md:6-11 | no primary data store in a region |
| ENT-005 | no | nicht-anwendbar | devkit-kontext.md sections 1 and 4 D32 | no pentest promised |
| ENT-006 | no | nicht-anwendbar | no trust center document | no security questionnaire |
| ENT-007 | no | nicht-anwendbar | devkit-kontext.md sections 1 and 4 D13/D14 | no availability commitment |
| ENT-008 | no | nicht-anwendbar | AGENTS.md, confidentiality boundary | no customer-specific DPA commitments |
| FE-001 | no | nicht-anwendbar | devkit regeln D16; Package.swift:48-50 | no web frontend |
| FE-002 | no | nicht-anwendbar | no JS in the product path | no size budget needed |
| FE-003 | no | nicht-anwendbar | REIFEGRAD.md:81; devkit-kontext.md section 4 D16 | no web UI |

### A11Y (accessibility)

All five rows carry the caveat "MUST if BFSG applies, otherwise SHOULD
L2". The BFSG classification for a locally distributed macOS app is open
(`devkit-kontext.md:97` lists D18 as "yes, conditional"), and the technical
check applies regardless.

| ID | applies | Status | Anchor | Finding |
|---|---|---|---|---|
| A11Y-001 | yes, conditional | offen | devkit-kontext.md:97; no WCAG or EN 301 549 evidence in the repo | the catalog check is an axe-core scan aimed at a web interface; the macOS counterpart is the AX and VoiceOver acceptance, and that is pending |
| A11Y-002 | yes | offen | StatusItemController.swift:41-58; EditMenu.swift:19-42; HotkeyRecorder.swift:6; optimierungscodex/11-...:89 (QA-002) | keyboard paths for menu, settings, and hotkey exist, a complete keyboard walkthrough is missing, and the rail rows are gestures instead of semantic buttons |
| A11Y-003 | yes | erfuellt | Stilbook/AI_SESSION_MONITOR_Brand_Bookmark.md:479-480 (weakest status point 3,11:1, secondary text 5,35:1); SessionBoardView.swift:26; PanelContentView.swift:279; BeaconStyleFactoryTests.swift:225,315 | the contrast lower bounds are documented as measured, and "distinguishable without color" is evidenced with two tests |
| A11Y-004 | yes | offen | UsageOverviewView.swift:284-285; SettingsPages.swift:140,228; SessionBoardView.swift:58; roadmap.md:37 | AX labels are set selectively, but there is no VoiceOver walkthrough, and the hover and rail rows carry no semantic role |
| A11Y-005 | yes, conditional | offen | no accessibility statement in the repo (search empty) | a statement with status date, known limits, and feedback path does not exist; it becomes due with a BFSG classification |

## 7. Corrected rows in REIFEGRAD.md

Three rows were factually outdated. I re-dated them on 2026-10-17 with
evidence; `REIFEGRAD.md` is otherwise unchanged.

| ID | before | after | Evidence |
|---|---|---|---|
| `SEC-006` | nicht-anwendbar, "no SQL database" | erfuellt | `Sources/SessionSourceKit/OpenCodeSessionLabelReader.swift:56,65`: `SELECT title, time_updated FROM session WHERE id = ?` with `sqlite3_bind_text`, opened read-only |
| `TST-004` | offen, "Semgrep without Swift" | offen, new rationale | `.semgrep/aism-swift.yml` and `.github/workflows/security.yml:272-274` run blocking Swift rules since 2026-10-10; what stays open is only that rule findings of the lint half are informational (`ci.yml:82-88`) |
| `MNT-002` | offen, "no formatter gate in CI" | offen, new rationale | `ci.yml:82` runs `scripts/lint-swift.sh`, `ci.yml:106` proves the gate fail-closed; what stays open is that exit 1 is deliberately swallowed until the 69 non-layout findings are fixed |

I checked two further rows and deliberately **did not** touch them:

- `FIN-001` stands at "nicht-anwendbar, no usage-dependent production
  services". In the product path that is correct. The CI minutes of the private
  repo are usage-dependent, though, and on 2026-08-29 a run did not start
  because a spending limit was reached (`as-is-2026-09-23/readiness.md:179`).
  Whether the operator's GitHub account is a service "of the system" is a
  question for the operator. I therefore list the row as an open point, not as
  a completed correction.
- `DAT-005` (erfuellt, retention 24 h) and `PRV-007` (offen, deletion) stand in
  tension but do not contradict each other: the deadline is enforced, while the
  deletion path covers only the session data. The finding belongs in the table
  as a row for `PRV-007`, not as a change to `DAT-005`.

## 8. Structural gap: the evidence table covers only L0 and L1

`devkit/bin/reifegrad.mjs` generates rows only for requirements up to maturity
level L1. That is 96 of 219. Of the 130 IDs in the plan, 68 therefore have no
row and 62 have one; the remaining 34 rows of the table lie outside the plan.
The gate counters read worse than the actual state:

- Gate 3 reports 5/7 because `TST-006` and `AI-009` have no row. Both are not
  applicable to AISM.
- Gate 4 reports 9/10 because of `PRV-011`, not applicable until ADR-023 is
  built.
- Gate 5 reports 5/18 because 12 IDs from billing, operations, and data
  protection rights have no row. Only `PRV-003` is truly open.
- Gate 6 reports 1/7 because six MOB IDs have no row.

Recommendation: create a row for the requirements of gates 3 to 6, even if it
reads "nicht-anwendbar". A missing row cannot be told apart from "not checked",
and for a gate that is exactly the difference between passed and unknown.

## 9. Open points

Technical, in this order:

1. `PRV-006` and `PRV-007`: access, export, and deletion across all storage
   locations. This is the only open point from Gate 5 that is technical work
   today, and the only one with a deadline from the GDPR instead of from a
   release.
2. `REL-002`, `REL-003`, `REL-005`: a row for the ADR-021 network boundary in
   `ipc-and-privacy.md`, jitter and an upper bound for the status poll, an
   outage log per service.
3. `CIC-005`: exercise the documented rollback path once for real and record it
   with date and duration.
4. `OPS-001`, `OPS-003`, `OPS-004`, and `DOC-004`: incident process with severity
   levels, channel, archive, and the missing runbooks (rollback, deletion
   request).
5. `OBS-007`: monitor message age in the spool. The gap is small and fits the
   existing HealthSnapshot.
6. `PRF-005`: measure again on HEAD. The figure from 2026-08-16 no longer covers
   the hook, Cursor, Antigravity, and Muse work since then.
7. `SUP-007`: set a deadline for critical CVEs and retire one of the two bot
   configurations.
8. `PLT-001`: decide whether AISM needs a kill switch or not.
9. `A11Y-002` and `A11Y-004`: run a keyboard and VoiceOver walkthrough and mark
   up the rail and hover rows as semantic elements. This is the same run that
   `QA-002` has demanded since 2026-08-16.

Operator decision, not technology:

- `PRV-001` record, `PRV-003` reporting process, `LEG-002` privacy policy: the
  three rows that keep Gate 1 and Gate 2 open.
- `FIN-001`: does the CI minute consumption count as a usage-dependent service,
  and will a spending alert be set up?
- `SUP-003` and `SUP-008`: whether an SBOM and a provenance are needed before
  the first public download depends on the distribution channel.
- `BCP-005` and `ENV-001` stay open from the decisions of 2026-10-10.
- `PRV-011`: with ADR-023 option B built, a dated AI Act classification becomes
  due, not before.
- `A11Y-001` and `A11Y-005`: whether BFSG applies to a locally distributed
  macOS app. If the answer is yes, the WCAG AA evidence and the accessibility
  statement become mandatory instead of recommended.

## 10. Limits of this verification

- All evidence was read, not executed. No `swift test`, no app launch, no
  access to `~/Library`. Anyone who cites a test as proof did not see it run
  here.
- The required status checks on `main` rest on `gh api` from 2026-10-10. They
  were not re-verified.
- Network boundary and redaction are evidenced through static tests and code,
  not through a capture on the packaged bundle. An `lsof` or `tcpdump` proof on
  the signed artifact would be the stronger evidence.
- Real provider, AX, and system matrix, signing, notarization, and the packaged
  first launch stay open. They need real systems, not the desk. The path there
  is in [real-system-test-runbook.md](real-system-test-runbook.md) and
  [onboarding-manual-check.md](onboarding-manual-check.md).
- The "not applicable" classification is, in 68 cases, a derivation from the
  product scope, not always an existing row. Where the old table has no row, my
  classification is younger than the row next to it.
- The threshold question stays open whether the local metadata (paths, PIDs,
  session labels) are personal data. It decides eight `PRV` rows at once and is
  carried as unanswered in
  processing-record-draft.md and in
  `devkit-kontext.md`.

The procedure for future verification runs is in
[production-readiness-testing.md](production-readiness-testing.md).
