# Security Policy

## Supported Versions

AISessionMonitor is currently in `0.1.x` pre-release development. Security fixes are applied to `main` and shipped in the next pre-release build.

| Version | Supported |
| --- | --- |
| `0.1.x` (`main`) | Yes |
| Older snapshots | No |

## Reporting a Vulnerability

Do not open a public GitHub issue for security or privacy vulnerabilities.

Report vulnerabilities privately using GitHub Private Vulnerability Reporting on this repository:

- [Report a vulnerability](https://github.com/41yannik/AISM/security/advisories/new)

Include in your report:

- Affected component or file path (for example relay socket handling, OTLP receiver, Keychain storage, or update manifest verification).
- Minimal steps to reproduce or a proof of concept.
- Expected security or privacy invariant violated.
- Do not attach prompts, answers, credentials, personal paths, or unredacted window titles.

## Response Expectations

- Acknowledgement within 5 business days.
- Triage and remediation timeline once the issue is reproduced.
- Coordinated disclosure after a fix is available on `main`.

## Security and Privacy Boundary

AISessionMonitor processes local session lifecycle metadata on the Mac. Prompts, answers, raw notification text, and persistent full window titles never cross the allowlisted relay boundary. Outbound network calls are limited to two opt-in surfaces documented in [ADR-021](docs/architecture/adr-021-provider-accounts-and-quota-sources.md) (user-configured provider balance, org admin/cost, and team-spend endpoints plus the one-time user-initiated OpenRouter OAuth PKCE key exchange) and [ADR-027](docs/architecture/adr-027-zero-dependency-update-check.md) (user-triggered Ed25519-verified update checks against `https://aisessionmonitor.yannik-h-huber.de/latest.json`).
