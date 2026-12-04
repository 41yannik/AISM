# Provider radar (development side)

The provider radar is a weekly research job for the people building
AISessionMonitor. It finds new AI models, model vendors, agent clients and
editor extensions, compares them with what the catalog already knows, and
writes a dated report. It is **not part of the app**: the app makes no
network request for it, ships none of its code, and never changes its own
catalog at runtime (core rule 2). Every catalog change still goes through a
normal branch, tests and, for a new client, live acceptance.

Plan: weekly provider radar (2026-10-01, internal planning archive).

## Why a report and not an automatic update

A model prefix or vendor alias is a labelling fact and cheap to verify. A new
agent client is not: its hook or plugin contract, session layout and turn
semantics must be measured on a real installation before AISM may show its
state (core rule 1). The radar therefore proposes; a person decides.

## Sources

All checked on 2026-10-01, public, no key.

| Source | Endpoint | Gives |
|---|---|---|
| models.dev | `https://models.dev/api.json` | 225 providers with model IDs (incl. `xiaomi`, `mimo-v2.6-pro`) |
| OpenRouter | `https://openrouter.ai/api/v1/models` | 462 models from 64 vendor slugs, `vendor/model` IDs |
| ACP registry | `github.com/agentclientprotocol/registry`, one `agent.json` per agent | 42 ACP agents with distribution and launch args |
| VS Code Marketplace | `POST https://marketplace.visualstudio.com/_apis/public/gallery/extensionquery` | extension IDs, publishers, installs |
| Open VSX | `https://open-vsx.org/api/-/search?query=...` | the registry Cursor and Windsurf use |
| npm | `https://registry.npmjs.org/-/v1/search`, `https://api.npmjs.org/downloads/point/last-week/<pkg>` | new agent CLIs and their weekly downloads |
| GitHub releases | `gh api repos/<owner>/<repo>/releases` for every tracked client | version changes that may touch a hook or plugin contract |

Notes from the first probe:

- GitHub releases lag npm for some clients (MiMo Code: GitHub `v0.1.14`,
  installed `0.1.15`), and some repos tag SDKs separately (Qwen Code's latest
  tag was `sdk-typescript-v0.1.17`). Use npm versions where a package exists,
  and filter tags per client.
- npm keyword search is noisy (5 150 hits for `coding-agent`). Download counts
  and the ACP registry are the useful filters.
- Marketplace names are not evidence: a "grok" search returns GUI wrappers,
  chat clients and unrelated regex tools alike.

## Report

One Markdown file per ISO week under `docs/research/provider-radar/`, for
example `2026-W41.md`, with these sections:

1. **Model families**: model IDs whose prefix no entry in
   `ModelIdentityNormalizer.modelPrefixes` covers, grouped by vendor.
2. **Vendors**: vendor slugs not in `vendorAliases`.
3. **Agent clients**: ACP registry agents and npm agent CLIs not in
   `AIProviderCatalog`, with install path and launch signature.
4. **Editor extensions**: AI extensions above the install threshold, with
   their kind (A CLI wrapper, B ACP front end, C in-extension agent, D chat
   only) when the manifest makes it clear, otherwise "unclassified".
5. **Tracked client releases**: new versions of catalogued clients since the
   last run, with a link to the changelog, flagged for a contract check.

Each line carries its source URL and one proposed action:

| Action | Meaning | Follow-up |
|---|---|---|
| `prefix` | add a model prefix or vendor alias | small branch with a normalizer test |
| `client` | new agent client worth supporting | measurement plan, then catalog entry and live acceptance |
| `extension` | extension to map in the inventory table | table row with a test |
| `contract-check` | tracked client changed | re-run that client's acceptance or contract tests |
| `ignore` | out of scope | recorded in `decisions.json` so it is not proposed again |

## Decisions file

`docs/research/provider-radar/decisions.json` records every item a person has
accepted or rejected (ID, decision, date, reason). The collector skips items
listed there, so a rejected tool is not re-litigated each week.

## Running it

```bash
/opt/anaconda3/bin/python3 scripts/research/provider_radar.py \
  --out docs/research/provider-radar
```

Weekly runs use a user LaunchAgent (Monday 08:00, see the plan). The job
writes the report into the working tree and stops; it never commits, pushes
or opens a pull request.
