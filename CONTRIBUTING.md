# Contributing to AISessionMonitor

AISessionMonitor is built in small, testable increments. `main` should stay releasable; implementation, behavior fixes, and improvements belong on focused branches and reach `main` through pull requests.

## Branches

Update `main` before starting work:

```bash
git switch main
git pull --ff-only
git switch -c feat/short-description
```

Use the prefix that describes the change:

| Prefix | Purpose | Example |
|---|---|---|
| `feat/` | new user-visible capability | `feat/lifecycle-reconciliation` |
| `fix/` | incorrect behavior or regression | `fix/restart-state-drift` |
| `improve/` | refactor, performance, resilience, or UX improvement | `improve/fusion-diagnostics` |
| `docs/` | documentation-only work | `docs/adapter-contract` |
| `chore/` | repository, tooling, or release maintenance | `chore/release-signing` |

Keep each branch limited to one coherent outcome. If a change needs several independently useful stages, split it into a sequence of pull requests.

## Quality gate

Before pushing:

```bash
scripts/lint-swift.sh --full
swift build --build-tests
swift test
```

The strict `swift-format` lint must report no findings (CI runs it before the build), the build must finish without warnings and the full test suite must pass. Add or update tests whenever behavior changes. Keep architecture, module, CLI, and user documentation synchronized with the implementation.

Never commit prompts, answers, captured window titles, personal paths, credentials, signing material, generated build output, or real user state.

## Pull requests

Push the branch and open a pull request:

```bash
git push -u origin HEAD
gh pr create --fill
```

Every pull request should explain:

- what changed and why
- the user or developer impact
- relevant design decisions or tradeoffs
- the tests and manual checks performed
- documentation, migration, privacy, or security effects

Use a conventional title (`feat:`, `fix:`, `improve:`, `docs:`, `chore:`, `test:`, `ci:`, `build:`, `refactor:`, or `perf:`). Prefer small pull requests with a clear acceptance criterion. Resolve review conversations, keep the branch current with `main`, and wait for the required checks before merging: `Tests`, `PR Governance`, `Secrets`, `Dependencies`, `SAST`, and `Workflow hardening`. They are enforced on `main` for everyone, including administrators. Source changes normally require a matching test change. Squash-merging is preferred unless retaining a meaningful multi-commit history improves traceability.

### Self-review (one-person team)

This project currently has a single maintainer, so no second person approves a
pull request. The documented substitute is a **self-review pass**, performed
deliberately and after the change feels finished, never while writing it:

1. Read the full diff top to bottom in the PR view, not in the editor. The
   changed-files view surfaces accidental edits and leftovers that the working
   tree hides.
2. Tick every box in the [pull request template](.github/pull_request_template.md)
   only after actually performing that check. `PR Governance` blocks the merge
   on unchecked boxes, so an unticked box is a stop, not a formality.
3. Explicitly re-check the four project invariants for this diff: the privacy
   boundary, correctness over coverage, layer separation, and persistence
   migrations. Note in "Notes for reviewers" which of them the change touches
   and why it stays intact.
4. Write down anything you decided *not* to do and why. A deferred decision
   that is not written down becomes an invisible one.

An item that does not apply is explained in the notes and only then checked.

`CODEOWNERS` requests the repository owner automatically. The PR governance workflow checks title/body completeness, unchecked checklist items, source-without-tests changes, generated or sensitive files, and unusually large diffs. GitHub Copilot reviews—when enabled in the repository ruleset—use `.github/copilot-instructions.md` for project-specific correctness, privacy, concurrency, and migration rules.

Dependabot PRs keep their generated release-note body instead of the human PR template. Governance recognizes only the verified `dependabot[bot]` author and then restricts changed files to GitHub Actions workflows, `dependabot.yml`, `Package.swift`, and `Package.resolved`; normal build, test, ownership, and review checks still apply.

## Issues and improvements

Use the structured GitHub issue forms instead of blank issues:

- **Bug report** for incorrect or regressed behavior
- **Feature request** for a new user-visible capability
- **Improvement proposal** for correctness, resilience, performance, UX, testing, documentation, or maintainability

Each form applies a type label, adds `needs:triage`, assigns the repository owner, and requires acceptance or reproduction details. Security and privacy vulnerabilities must be reported through the private security-advisory link in the issue chooser.

## Architecture constraints

- `DomainCore` stays pure and UI-independent.
- `UIModel` contains testable presentation logic and does not import AppKit.
- `AppCore` coordinates application state on the main actor without owning platform UI.
- `AppKitUI` stays thin and delegates behavior to lower layers.
- All mutable monitor state flows through the `SessionStore` actor and ordered ingestion path.
- Weak or stale evidence must not override fresher, stronger evidence.
- Prompt and answer content must not cross the relay allowlist boundary.

Read [the development guide](docs/guides/development.md) and the relevant [module documentation](docs/modules/) before changing a boundary.
