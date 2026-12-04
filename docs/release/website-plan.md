# AISM Website Plan (Draft)

> **PLAN for the operator, 2026-11-03. Nothing here is built, bought or
> legally reviewed.** It fixes the decisions taken so far, the page set, the
> media rules and the legal duties with their evidence state. Public download
> stays NO-GO ([release-checklist.md](release-checklist.md)); the item list
> with repository sources lives in
> website-legal-pack-draft.md.

## 1. Decisions of 2026-11-03

- **Own domain.** AISM gets its own address, not a subpage of the owner's
  personal site. Domain name and registrar: **Operator decision**, open.
- **Order.** Colleague beta first (colleague-beta-guide.md),
  then the domain and the site, then Developer ID and notarization before the
  download opens to strangers. Developer ID and notarization are deferred for
  the invited colleague only; a stranger who meets the Gatekeeper block on a
  public download has no reason to trust "Open Anyway".

## 2. Hosting and stack

- Static site, EU hosting, no server-side code. Pattern: the owner's personal
  website repository (outside this repository, read-only check on
  2026-11-03): Next.js static export, GSAP and Framer Motion, security headers
  in `.htaccess`, deploy from GitHub Actions per SFTP. The AISM site copies
  the pattern into its own repository; nothing here pins that stack.
- No tracking, no analytics, no cookies, no third-party embeds, no external
  fonts or CDNs. Videos are self-hosted files, never YouTube or Vimeo embeds.
  The privacy policy then covers the host relationship and its server logs
  plus e-mail contact.
- The download is a plain file set on the same host: DMG, `.sha256`,
  `build.json` and `verify-installed-build.sh` per
  [distribution.md](distribution.md) and
  [install-update-uninstall.md](install-update-uninstall.md);
  [packaging guide](../guides/packaging.md) for `build.json` and the verifier.

## 3. Pages

| Page | Content | Source in the repository |
|---|---|---|
| Home | hero video of the menu bar switching between working, waiting and done; one-line promise; download button | [README.md](../../README.md), Stilbook |
| Funktionen | session states, window jump, usage limits, supported tools | supported tools: [provider integrations](../guides/provider-integrations.md) and the provider table in [release-notes-0.1.0-beta.md](release-notes-0.1.0-beta.md) (wording per website-legal-pack-draft.md §2.5); usage accounts: `Sources/DomainCore/UsageAccountCatalog.swift` |
| Datenschutz der App | what AISM reads, what it never stores or sends, its network cases (quota fetch, OpenRouter sign-in exchange, provider programs and browser sign-ins) | [data-inventory.md](data-inventory.md), [ADR-021](../architecture/adr-021-provider-accounts-and-quota-sources.md), `Sources/AppKitUI/Resources/Legal/Datenschutzinformationen.md` |
| Download | version, SHA-256, macOS 14 or later, Apple silicon, first-start steps, install/update/uninstall | [install-update-uninstall.md](install-update-uninstall.md), `Resources/Info.plist` |
| Impressum | provider information per § 5 DDG | none yet, see §5 |
| Datenschutzerklärung | the website's own processing: server logs, e-mail contact | none yet, see §5 |
| Lizenz | the MIT License text | `LICENSE` (MIT) |

Each page exists in German and English. Release notes and known limitations
link from the download page ([release-notes-0.1.0-beta.md](release-notes-0.1.0-beta.md),
[known-limitations.md](known-limitations.md)).

## 4. Design and media

- Brand per Stilbook:
  black and white, the monitor glyph of the app icon
  (`Stilbook/AISM-App-Icon.png`), Vanguard for brand and navigation, Athelas
  for explanation. Web embedding of both families needs a documented license
  check first (AGENTS.md rule 11, [typography.md](../design/typography.md)).
- Motion: scroll-driven scenes that show one session moving through its
  states, the panel opening from the menu bar, and the window jump. Every
  animation respects `prefers-reduced-motion`.
- Media capture: screen recordings and stills from a demo run with an
  invented project and invented sessions, recorded on a clean test account.
  No real prompt, answer, path, window title or provider account appears in
  any frame (AGENTS.md rule 10). Provider names and marks follow
  [provider-marks.md](../design/provider-marks.md).
- Performance budget and accessibility (contrast in every state, focus,
  reflow) get measured before launch, not estimated.

## 5. Legal duties and evidence (RECHTS-GATE)

| Duty | Primary source | State |
|---|---|---|
| Impressum: the eight items of § 5 Abs. 1 DDG (listed in processing-record-draft.md §5.5) | § 5 Abs. 1 DDG, gesetze-im-internet.de/ddg/__5.html, retrieved 2026-11-03 | open: the norm text is retrieved, but whether a free download is a "geschäftsmäßige, in der Regel gegen Entgelt angebotene" service and which items apply is not settled (processing-record-draft.md §5.7) |
| Privacy policy content at collection (controller, purposes, legal basis, recipients, storage, rights, complaint) | Art. 13 DSGVO, EUR-Lex | open: the retrieval on 2026-11-03 returned an empty page; re-fetch before writing |
| Legal basis for hosting server logs | Art. 6 Abs. 1 lit. f DSGVO | open |
| No consent banner when the site sets no cookies and reads nothing from the device | § 25 TDDDG | open |
| Data processing agreement with the host | Art. 28 DSGVO | open |
| Open-source license (MIT) | `LICENSE` (MIT); [oss-release-decision-2026-12-04.md](oss-release-decision-2026-12-04.md) | decided (MIT) |
| Trademark use of provider names | [dependency-and-brand-inventory.md](dependency-and-brand-inventory.md), [provider-marks.md](../design/provider-marks.md) | open (descriptive compatibility use documented; formal sign-off open in legal-approvals.md) |

Verdict: 1 decided (MIT license), 6 open. No Impressum, privacy or EULA text gets written
from model memory; each text cites its source with a retrieval date and goes
through legal-approvals.md.

## 6. Steps after the beta

1. Operator picks and registers the domain; hosting account in the EU.
2. Legal texts per §5, each with its source, then legal review.
3. Demo capture on a clean test account; media review against AGENTS.md rule 10.
4. Build the site in its own repository; measure accessibility and load.
5. Developer ID, notarization, notarized DMG; the download block shows its
   SHA-256.
6. Launch only after release-checklist.md turns the public download to GO.
