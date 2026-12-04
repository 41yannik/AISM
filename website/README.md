# AISessionMonitor Website (`aisessionmonitor.yannik-h-huber.de`)

Static, zero-dependency open-source landing page for AISessionMonitor (AISM), licensed under the MIT License and developed at `https://github.com/41yannik/AISM`.
No JavaScript execution, no cookies, no analytics, no external fonts or CDNs.

## Files

- `index.html`: English MIT open-source landing page with Visual Snapshots showcase gallery, GitHub repository and GitHub Releases CTAs, verified v0.1.0 Build 2 SHA-256 checksum, build-from-source instructions, macOS 14 vs macOS 15+ Gatekeeper guidance, status semantics, honest AI clients matrix, complete 6-step setup and clean uninstall guide, release notes, OpenGraph/Twitter tags, and `SoftwareApplication` / `SoftwareSourceCode` JSON-LD.
- `assets/snapshot-*.png`: Four 2x retina (1920x1200) dark-chrome UI snapshots (`snapshot-compact-rail.png`, `snapshot-session-board.png`, `snapshot-privacy-flow.png`, `snapshot-onboarding-settings.png`).
- `datenschutz.html`: Privacy notice (German DSGVO Art. 13) covering Hetzner static hosting, GitHub Releases (including US transfer notice), local on-device processing, all eight ADR-021 `allowedHosts`, and the opt-in update check on `aisessionmonitor.yannik-h-huber.de`. Controller contact details link to `https://yannik-h-huber.de/impressum/`.
- `styles.css`: Matte dark palette and layout following `Stilbook/AI_SESSION_MONITOR_Brand_Bookmark.md` with honest system font fallbacks per `docs/design/typography.md`.
- `og-image.png`: 1200x630 OpenGraph and Twitter Card social preview image.
- `latest.json`: Ed25519-signed and verified update manifest (`SignedUpdateManifest` `{payload, signature}` envelope per ADR-027 and `Sources/UpdateCheckKit/UpdateManifest.swift`) for v0.1.0 (Build 2, SHA-256 `acb1505a08c74a5532c75b9bf570490f5ba6136f211102ca525ff9022a629cde`). Regenerate and verify with `scripts/sign-update-manifest.swift` on future releases.
- `robots.txt`, `sitemap.xml`, `llms.txt`: Search engine and AI crawler discovery files.
- `.well-known/security.txt`: RFC 9116 security contact metadata.
- `.htaccess`: Apache security headers (HSTS, strict CSP `style-src 'self'`, `nosniff`, `DENY`), HTTPS redirect (without `www.` rewrite), MIME types, and cache rules.

## Local Preview

```bash
python3 -m http.server 8080 --directory website
```

Open `http://127.0.0.1:8080/` in a browser.

## Hetzner konsoleH Deployment (`aisessionmonitor.yannik-h-huber.de`)

This site runs on Hetzner static Apache hosting alongside `yannik-h-huber.de`:

1. **Create the subdomain in Hetzner konsoleH:**
   - Add subdomain `aisessionmonitor.yannik-h-huber.de` pointing to its own document root (for example `/public_html/aisessionmonitor`).
   - Enable Let's Encrypt TLS certificate for `aisessionmonitor.yannik-h-huber.de`.
2. **Prepare the signed update manifest (when publishing a release):**
   - Publish the v0.1.0 pre-release artifact and `.sha256` checksum on `https://github.com/41yannik/AISM/releases`.
   - Update `website/latest.json` (`payload.version`, `payload.build`, `payload.sha256`, and `signature`) using `scripts/sign-update-manifest.swift` with the offline Ed25519 release key (never commit private keys).
3. **Upload via `rsync` over SSH, SFTP, or konsoleH WebFTP:**
   - Using `rsync` (recommended, preserves `.htaccess`, `.well-known/`, `assets/`, and the signed `latest.json`):
     ```bash
     rsync -avz --delete --exclude='README.md' --exclude='.DS_Store' --exclude='._*' --exclude='.git*' website/ <sftp-user>@<hetzner-host>:<remote-document-root>/
     ```
     `website/latest.json` is genuinely Ed25519-signed and verified for v0.1.0 (Build 2) and is included in deploy.
   - Or upload all files from `website/` (including hidden files `.htaccess` and `.well-known/security.txt`, `assets/`, and `latest.json`, excluding `README.md`) via SFTP in your SFTP client or CI workflow.
   - Using konsoleH WebFTP:
     - Enable showing hidden dotfiles in WebFTP before uploading so `.htaccess` and `.well-known/` are visible and confirmed in place.
     - Create the `assets/` and `.well-known/` subdirectories manually if WebFTP does not create nested directories automatically, then upload `assets/snapshot-*.png` and `.well-known/security.txt` into them.
     - Exclude `README.md`, `.DS_Store`, and macOS `._*` sidecar files from the upload.
4. **Verify after upload:**
   - Confirm `http://aisessionmonitor.yannik-h-huber.de/` redirects to `https://aisessionmonitor.yannik-h-huber.de/` and sends `Strict-Transport-Security` and `Content-Security-Policy`.
   - Confirm `https://aisessionmonitor.yannik-h-huber.de/latest.json` returns HTTP 200 with `application/json` and `Cache-Control: no-cache, no-store, must-revalidate`, and validates against the public Ed25519 release key.
   - Confirm `https://aisessionmonitor.yannik-h-huber.de/assets/snapshot-compact-rail.png`, `og-image.png`, `robots.txt`, `sitemap.xml`, `llms.txt`, and `.well-known/security.txt` return HTTP 200.
   - Confirm `datenschutz.html` and the external imprint link (`https://yannik-h-huber.de/impressum/`) work in one click from the footer.

## Typography License Gate

Per `AGENTS.md` rule 11 and `docs/design/typography.md`, webfont files for Vanguard and Athelas must not be bundled until web licensing is documented in `docs/release/dependency-and-brand-inventory.md`. Until then, `styles.css` uses honest system fallbacks without claiming to embed Vanguard or Athelas.
