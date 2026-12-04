# OSS Release Decision (2026-12-04)

**Status:** Decided (2026-12-04)
**Repository:** `https://github.com/41yannik/AISM`
**Website:** `https://aisessionmonitor.yannik-h-huber.de`

## Decisions

1. **Open-source release (MIT): GO.**
   AISessionMonitor is released as open-source software under the MIT License in a clean public GitHub repository (`41yannik/AISM`). Earlier plans for proprietary licensing, a paid final version, Merchant-of-Record integration, and `LicensingKit` enforcement (ADR-009) are superseded and retired.
2. **Ad-hoc signed DMG (`v0.1.0`): GitHub Pre-Release.**
   The ad-hoc signed `arm64` disk image (`AISessionMonitor-0.1.0.dmg`, built with `./scripts/make-dmg.sh`) is published strictly as a GitHub Pre-Release with its SHA-256 checksum, explicit macOS 15+ Gatekeeper instructions (`System Settings -> Privacy & Security -> Open Anyway` and `xattr -d com.apple.quarantine`), and a clear disclosure that ad-hoc updates can reset macOS Accessibility and AppleEvents permissions.
3. **Notarized direct download: stays NO-GO.**
   A notarized public direct download remains `NO-GO` until Apple Developer ID signing, notarization, stapling, and the remaining real-machine host and provider acceptance checks are completed.
4. **Update-check host rename (ADR-027 amendment).**
   The static website and manual Ed25519 update-check manifest endpoint move to `https://aisessionmonitor.yannik-h-huber.de/latest.json`.
