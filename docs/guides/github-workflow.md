# GitHub workflow and automation

This repository keeps `main` releasable by combining protected branches, structured issue intake, automated policy checks, Swift CI, ownership, and optional Copilot review.

## Pull request flow

1. Create a focused branch from current `main`.
2. Use a conventional PR title: `feat:`, `fix:`, `improve:`, `docs:`, `chore:`, `test:`, `ci:`, `build:`, `refactor:`, or `perf:`.
3. Complete every section and checkbox in the pull request template.
4. Wait for the relevant checks: `Tests` (macOS build/test, package-relevant paths only), `Docs` (static documentation and source-state, Linux), and `PR Governance`.
5. Address CODEOWNERS and Copilot/human review comments and resolve all conversations.
6. Squash-merge, then delete the source branch.

`PR Governance` checks metadata and repository policy. It does not replace functional review: reviewers must still inspect state transitions, concurrency, privacy boundaries, migrations, platform behavior, and the adequacy of tests.

## CI layout

GitHub-hosted macOS runners bill at 10× the Linux rate, so the workflows split
work by where it must run:

- **`ci.yml` — Tests (macOS).** The macOS job runs only when package-relevant
  paths (`Sources`, `Tests`, `Resources`, `config`, `scripts`, `Package.swift`,
  `Package.resolved`, workflow files) change. On `main` pushes a `paths:`
  filter decides that. On PRs the workflow always starts and a short Linux job
  decides; a skipped job still reports the required "Tests" check, so
  docs-only PRs can merge. On PRs it builds, runs the suite,
  syncs the test count against the technical baseline, and rejects private Apple
  symbols. On `main` it additionally runs the clean full build, renders the
  views, and packages/verifies the credential-free release artifact.
- **`docs.yml` — Docs (Linux).** Runs on every PR and `main` push at 1×. It
  performs the static documentation gates (existence, dead links, retired
  wording, UI contracts, package fingerprint) and the source-state
  classification check, so docs-only PRs stay gated without a macOS runner.
- **`security.yml` — Security (Linux).** Secret, dependency, SAST, workflow-
  hardening and lint gates, plus the optional Claude review. Always runs; a
  secret can land in any file.
- **`pr-governance.yml` — PR Governance (Linux).** Conventional title, PR body
  sections, checklist completion, and repository policy.

## Issue flow

The issue chooser provides bug, feature, and improvement forms. Each form labels and assigns the issue automatically. During triage:

```bash
gh issue list --label "needs:triage"
gh issue edit <number> --remove-label "needs:triage" --add-label "priority:P1,area:lifecycle"
gh issue develop <number> --name "fix/short-description" --checkout
```

Close an issue from a pull request by adding `Closes #<number>` to the PR body.

## Automated dependency improvements

Dependabot checks GitHub Actions and Swift packages every Monday. It opens labeled, assigned pull requests; those pull requests go through the same tests, governance, ownership, and review process as normal work.

## Repository administration

Useful verification commands:

```bash
gh api repos/41yannik/AISM/branches/main/protection
gh api repos/41yannik/AISM/rulesets
gh run list --repo 41yannik/AISM
gh pr checks <number> --repo 41yannik/AISM
```

Automatic Copilot review requires a paid Copilot plan and an active branch ruleset with `copilot_code_review`. CodeQL for this private personal repository additionally requires GitHub Code Security; without that entitlement the code-scanning API returns `403`.
