# ADR-027: Zero-Dependency User-Triggered Update Check

**Status:** Accepted (2026-12-04)
**Scope:** `UpdateCheckKit`, `AppKitUI` (`UpdateCheckController`, menu bar item, About settings page), `NetworkBoundarySweepTests`, `NetworkBoundaryPinningTests`, `Datenschutzinformationen.md`, `scripts/sign-update-manifest.swift`.

## Context

AISessionMonitor is distributed as a signed, notarized macOS DMG outside the Mac App Store. Users need a trustworthy way to check whether a newer release is available without weakening two core project invariants:

1. **Zero third-party dependencies (`AGENTS.md` rule 6).** `Package.swift` carries no external packages. Adopting Sparkle 2 (Option B in `docs/release/launch-runbook.md` section 5.1) would require opening the zero-dependency rule and maintaining an external updater framework.
2. **Strict privacy and network boundary (`AGENTS.md` rule 2, ADR-021).** No background polling without explicit user action, no telemetry, no unique client or machine identifiers, and every outbound network host must be pinned in `NetworkBoundarySweepTests` and `NetworkBoundaryPinningTests`.

## Decision

Implement Option A from `docs/release/launch-runbook.md` section 5.1 as a pure Swift module `UpdateCheckKit` using only `Foundation` and `CryptoKit`:

1. **Single fixed HTTPS endpoint.** The update manifest is fetched exclusively from `https://aisessionmonitor.yannik-h-huber.de/latest.json`.
   - Scheme must be `https`.
   - Host must match `aisessionmonitor.yannik-h-huber.de` (case-insensitive).
   - Standard HTTPS port only (`url.port == nil`), no embedded credentials (`url.user == nil`, `url.password == nil`), exact path `/latest.json`, no query or fragment.
2. **Ephemeral transport and redirect refusal.** Requests use `URLSessionConfiguration.ephemeral` (no cookies, no URL cache, no credential storage, `.reloadIgnoringLocalCacheData`, 10 s timeout, 64 KiB response cap). `httpAdditionalHeaders` sets a fixed neutral `User-Agent: AISM-UpdateCheck` and suppresses `Accept-Language` so CFNetwork does not transmit app version, build number, Darwin/CFNetwork version, or user locale. Only `GET` with `Accept: application/json` is sent. Redirects to any URL that does not satisfy `UpdateCheckEndpoint.isAllowedManifestURL(_:)` are refused. No version, build, OS, hardware, locale, or user identifier is transmitted.
3. **User-triggered only.** There is no launch-time check, no background timer, and no automatic download. A check runs only when the user explicitly selects **"Nach Updates suchen …"** in the status bar menu or **"Nach Updates suchen …"** in **Einstellungen -> Über AISM**.
4. **Ed25519 signature verification via CryptoKit.** `latest.json` carries a JSON envelope with `payload` and `signature` (base64-encoded 64-byte raw Ed25519 signature):
   - `payload` fields: `scheme` (`1`), `product` (`"de.yannik.AISessionMonitor"`), `version` (semantic version `major.minor.patch`), `build` (positive integer), `sha256` (64 lowercase hex characters), `releaseNotesURL`, and `dmgURL`.
   - The signature is computed and verified over the canonical JSON encoding of `payload` (`JSONEncoder` with `[.sortedKeys, .withoutEscapingSlashes]`).
   - Both `releaseNotesURL` and `dmgURL` must be HTTPS URLs on `aisessionmonitor.yannik-h-huber.de` with standard port and no credentials.
5. **Fail-closed policy.** Any missing or unconfigured embedded public key, invalid current bundle version/build, non-allowlisted URL, network or HTTP error, oversized body, malformed JSON, invalid Ed25519 signature, or invalid payload field returns `.unavailable(reason)`. The app never claims to be up to date on failure and never opens an unverified URL.
6. **Version comparison.** Semantic version `(major, minor, patch)` is compared first; when equal, the integer `build` number breaks ties. Strictly newer releases return `.updateAvailable(...)`; equal or older manifest versions return `.upToDate(...)`.
7. **Browser hand-off only.** When an update is available, the user is shown the verified version, build, and SHA-256 checksum and can choose to open the verified `dmgURL` or `releaseNotesURL` in their default browser. `UpdateCheckController` re-checks `UpdateCheckEndpoint.isAllowedBrowserURL(_:)` before calling `NSWorkspace.shared.open(_:)`.
8. **Offline signing workflow.** `scripts/sign-update-manifest.swift` generates an Ed25519 keypair and signs/verifies `latest.json` manifests. Private keys are never committed to the repository; only the base64 public key is embedded in `UpdateCheckKit` once generated for release.

## Consequences

- `Package.swift` stays free of third-party dependencies.
- Outbound network allowlist grows by one fixed host (`aisessionmonitor.yannik-h-huber.de`), pinned in `NetworkBoundarySweepTests` and `NetworkBoundaryPinningTests` and documented in `Sources/AppKitUI/Resources/Legal/Datenschutzinformationen.md`.
- Until the offline release Ed25519 keypair is provisioned and its public key embedded in `UpdateChecker.releasePublicKeyBase64`, the update check fails closed honestly with `.unavailable(.unconfiguredPublicKey)` without making a network request.
- **Freeze-attack / no-expiry trade-off:** `UpdateManifestPayload` intentionally carries no expiration timestamp (`notAfter`) in scheme 1 so the offline release key does not need periodic re-signing when no new release ships. Consequently, an attacker who compromises the static host could replay an older validly signed `latest.json` (freeze attack), causing clients on that version to report `.upToDate`. This trade-off is accepted for the zero-dependency manual beta check and can be tightened in a future manifest scheme if needed.
- Users still download and install the DMG manually in their browser; fully automatic in-app replacement remains deferred unless a future ADR revisits Option B.

## Amendment (2026-12-04): Host Rename

The static project website and update-manifest host were renamed from the initial short subdomain to `aisessionmonitor.yannik-h-huber.de` (`https://aisessionmonitor.yannik-h-huber.de/latest.json`). All endpoint validation rules, ephemeral transport constraints, Ed25519 signature verification, and fail-closed policies remain unchanged.
