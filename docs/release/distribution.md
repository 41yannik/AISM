# Distribution: the v0.1 disk image

Owner decision 2026-10-23: AISM v0.1 ships as a DMG that users download from
the internet. Owner decision 2026-11-03: the public download on the website is
this DMG plus its `.sha256`. This page describes how the image is built, what the two signing
modes mean, what the owner runs once a Developer ID exists, and what a user
sees when the image is only ad-hoc signed. Signing and notarization stay a
release gate ([release checklist](release-checklist.md)); nothing here
publishes anything.

Tools: `hdiutil`, `codesign`, `ditto`, `plutil`, `lipo`, `shasum`, `spctl`,
`xcrun notarytool`, `xcrun stapler`. No third-party packaging tool.

Toolchain: the release build needs Xcode's macro plugins (SwiftUI `@State`
in `OnboardingView`); with the Command Line Tools active it fails inside
`swift build`. Both scripts apply the rule of `.claude/test-command`: when the
active `DEVELOPER_DIR` has no `XCTest.framework` and
`/Applications/Xcode.app` exists, they export
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` before building
and say so in the log (`==> toolchain: ...`).

## Scripts

| Script | Role |
| --- | --- |
| `scripts/package-app.sh [--adhoc \| --developer-id ID]` | release build, bundle assembly, inside-out signing, build manifest, ZIP, standalone verifier |
| `scripts/make-dmg.sh` | calls `package-app.sh`, checks every executable, builds the compressed image, optional notarization, `hdiutil verify`, SHA-256 |
| `scripts/test-make-dmg.sh` | self-test: refusals before any tool runs, plus one real ad-hoc image mounted and checked |
| `scripts/test-package-app-dirty-guard.sh` | provenance guard and verification-run switch of `package-app.sh` |

## Release metadata

`config/release.env` is the single source: `APP_VERSION=0.1.0`,
`APP_BUILD=1`, `RELEASE_CHANNEL=Direct-Beta`. `package-app.sh` substitutes
them into `Resources/Info.plist`, which carries:

- `CFBundleIdentifier` `de.yannik.AISessionMonitor`
- `CFBundleShortVersionString` `0.1.0`, `CFBundleVersion` `1`
- `LSMinimumSystemVersion` `14.0` (matches `platforms: [.macOS("14.0")]` in
  `Package.swift`; both slices of a universal build carry `minos 14.0`)
- `LSUIElement` `true`: menu bar app, no Dock icon
- `NSAppleEventsUsageDescription` for the Terminal tab jump

The template contains no personal path; `test-make-dmg.sh` greps the mounted
bundle's text files for `/Users/` and fails on a hit. Raise `APP_BUILD` for
every image that reaches a user, even when the version stays `0.1.0`.

## Architecture

The DMG defaults to `arm64`. Reason, measured 2026-10-23 on Swift 6.4
(swiftbuild): `swift build -c release --arch arm64 --arch x86_64` compiles
every target without a warning and produces fat `aism` and `aism-relay`
binaries whose slices both carry `minos 14.0`, but the product aggregation
step prints

```
warning: The x86_64 architecture is deprecated for your deployment target (macOS 27.0).
```

against the host SDK on every invocation, including no-op rebuilds. The
project treats a build warning as a failure, so the default image is built
without the slice the warning targets. `package-app.sh` keeps its universal
default for CI (`AISM_BUILD_ARCHES`), and `make-dmg.sh --arch "arm64 x86_64"`
produces a universal image on request. Revisit when the toolchain stops
printing the message or when an Intel tester needs the image.

## Signing modes

`package-app.sh` signs inside-out, the order notarization requires:

1. every executable file under `Contents/` except the main binary
   (`Contents/MacOS/aism-relay` today; a CLI or XPC helper would be picked up
   by the same `find`),
2. every nested bundle (`Contents/Resources/AISessionMonitor_AppKitUI.bundle`),
3. the app, with `Resources/AISessionMonitor.entitlements`
   (`com.apple.security.automation.apple-events`).

All three modes use `--options runtime` (hardened runtime). After signing the
script runs `codesign --verify --deep --strict` on the app and
`codesign --verify --strict` on every nested executable; `make-dmg.sh` repeats
the per-executable check and additionally requires the `runtime` flag on each.

| Mode | Selected by | Timestamp | Gatekeeper |
| --- | --- | --- | --- |
| ad-hoc (`-`) | `make-dmg.sh` default, `--adhoc`, `AISM_SIGNING_IDENTITY=-`, any `AISM_VERIFICATION_RUN` | none | rejected |
| local (`AISM Local Signing`) | `package-app.sh` auto when the self-signed identity exists; never used by `make-dmg.sh` | none | rejected |
| Developer ID | `--developer-id "Developer ID Application: ... (TEAMID)"` | `--timestamp` (Apple's server) | passes only after notarization |

Rules that hold in every mode:

- A Developer-ID build is refused unless the package-relevant tree is `clean`
  (`scripts/detect-source-state.sh`); dirty and provenance-less trees stop
  before any tool runs.
- `AISM_VERIFICATION_RUN=1` (set by every test and by CI) forces ad-hoc and
  drops any notary profile. `make-dmg.sh --notarize` in such a run exits 2
  instead of producing an unnotarized image that claims otherwise.
- The build manifest `AISessionMonitor.build.json` records `signingMode`;
  `make-dmg.sh` reads it back and labels the image from the manifest, not from
  its own flags.

## Building the image

```sh
# ad-hoc, arm64, into dist/dmg (gitignored)
./scripts/make-dmg.sh

# somewhere else, universal
./scripts/make-dmg.sh --output /path/outside/the/checkout --arch "arm64 x86_64"
```

Output in the chosen directory:

- `AISessionMonitor-0.1.0.dmg`: UDZO (zlib level 9), HFS+, volume
  "AI Session Monitor", containing `AISessionMonitor.app` and a symlink
  `Applications -> /Applications`
- `AISessionMonitor-0.1.0.dmg.sha256`: `shasum -a 256` line
- `AISessionMonitor.build.json`: the `package-app.sh` build manifest
- `verify-installed-build.sh`: the standalone verifier for installed copies
- `notary-dmg-result.json`: only after `--notarize`

Plain files only; the bundle and ZIP that `package-app.sh` produces stay in
the staging directory and go away with it (the bundle is inside the image).

The output directory must be ignored by git when it lies inside the checkout
(`dist/`, `.build/`); a tracked path is refused with exit 2. The guard judges
the resolved path, so an ignored symlink that points into tracked paths is
refused as well, and a publish target that exists as a directory or symlink
is refused before the build. `--arch` accepts only `arm64` and `x86_64`, and
a `--developer-id` the keychain does not hold is refused before the build.

The script packages, creates, signs, notarizes and verifies the image in a
private `mktemp` directory inside the output directory, computes the checksum
there, and only after every check has passed renames each file over its final
name. Same filesystem, so the rename is atomic: a failed run leaves a previous
image and its checksum byte-identical, deletes nothing but its own staging
directory, and never removes files it did not write.

Check an image by hand:

```sh
hdiutil verify AISessionMonitor-0.1.0.dmg
shasum -a 256 -c AISessionMonitor-0.1.0.dmg.sha256
hdiutil attach -nobrowse -readonly -mountpoint /tmp/aism-mnt AISessionMonitor-0.1.0.dmg
codesign --verify --deep --strict --verbose=2 /tmp/aism-mnt/AISessionMonitor.app
spctl --assess --type execute --verbose=2 /tmp/aism-mnt/AISessionMonitor.app
hdiutil detach /tmp/aism-mnt
```

## Notarization (owner, once a Developer ID exists)

Prerequisites: an Apple Developer Program membership, a "Developer ID
Application" certificate in the login keychain, an app-specific password or an
App Store Connect API key. None of this exists as of 2026-10-23;
`scripts/create-local-signing-identity.sh` is unrelated (self-signed,
development only) and is not part of this path.

1. Store the notary credentials once, in the keychain, never in the repo:

   ```sh
   xcrun notarytool store-credentials aism-notary \
       --apple-id "<apple-id>" --team-id "<TEAMID>" --password "<app-specific password>"
   ```

2. Build from a clean checkout of the release commit:

   ```sh
   ./scripts/make-dmg.sh --output ~/Desktop/aism-release \
       --developer-id "Developer ID Application: <Name> (<TEAMID>)" \
       --notarize --keychain-profile aism-notary
   ```

   What runs, in order: `package-app.sh` signs the bundle inside-out with
   timestamp, submits the ZIP (`notarytool submit --wait`), staples the app;
   `make-dmg.sh` images the stapled app, signs the DMG, submits the DMG,
   checks the JSON `status` is `Accepted`, staples the DMG, validates the
   staple, and runs `spctl --assess --type open --context
   context:primary-signature` on the image and `spctl --assess --type
   execute` on the app. A rejected submission stops the run; the log is at
   `xcrun notarytool log <submission id> --keychain-profile aism-notary`.

3. Confirm on a second Mac (or after `xattr -w com.apple.quarantine ...`) that
   the downloaded image opens without the Gatekeeper refusal below, then
   record the submission ID in the [release checklist](release-checklist.md).

## Gatekeeper behaviour for ad-hoc images

An ad-hoc signed app has no Developer ID and no notarization ticket. On a
downloaded image macOS attaches the quarantine attribute, and the first open
shows "AISessionMonitor.app cannot be opened because the developer cannot be
verified" (macOS 14) or "Apple could not verify ... is free of malware"
(macOS 15 and later). `spctl --assess --type execute` reports `rejected`;
`test-make-dmg.sh` records that verdict and does not fail on it.

A tester who received the image from the owner can still run it:

- macOS 14: right-click the app in `/Applications`, choose "Open", confirm
  "Open" in the dialog. Once.
- macOS 15 and later: open the app once (it is blocked), then System Settings
  > Privacy & Security, scroll to the Security section, "Open Anyway", confirm
  with the account password. The right-click shortcut no longer bypasses the
  check there.
- Alternatively remove the quarantine attribute before the first start:
  `xattr -d com.apple.quarantine /Applications/AISessionMonitor.app`.

Two consequences of ad-hoc that are not Gatekeeper: the Accessibility grant is
bound to this exact build and has to be re-granted after every update
(`install-update-uninstall.md`), and a build on another Mac produces a
different signature even from the same source.

## Publishing the checksum

Publish `AISessionMonitor-0.1.0.dmg.sha256` next to the image and repeat the
hash in the release notes, so a recipient can run `shasum -a 256 -c` after
the download. A checksum published only on the same page as the download
protects against a corrupted transfer, not against a replaced file; the
notarization ticket and the Developer-ID signature are what bind the image to
the owner. Keep `AISessionMonitor.build.json` with the release: it
pins version, build, source revision, source fingerprint, signing mode,
architectures and both executable hashes, and
`verify-installed-build.sh` checks an installed copy against it
without a checkout. The bundle is not published next to it, so pass both
paths explicitly:
`./verify-installed-build.sh /Applications/AISessionMonitor.app ./AISessionMonitor.build.json`.

## What this does not cover

- Uploading, hosting, release pages, update feeds: out of scope, by decision.
- The real Developer-ID and notarization run: the code path exists and its
  refusals are tested, but no identity exists yet, so the success path has not
  run against Apple's service.
- A clean-device acceptance of the downloaded image
  ([real-system-test-runbook](real-system-test-runbook.md)).
  The headless sandbox half runs as `scripts/fresh-machine-check.sh`
  ([evidence 2026-10-24](fresh-mac-check-2026-10-24.md)); the owner half in a
  new macOS user account is the [fresh-Mac runbook](fresh-mac-runbook.md).
