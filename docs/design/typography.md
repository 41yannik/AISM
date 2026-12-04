# Typography standard

**Status:** Normative design rule; native embedding blocked by font licensing

**Last updated:** 2026-08-11

**Canonical pair:** Athelas + Vanguard

This document is the implementation contract for the typography decision in
the brand bookmark. It applies to future product UI, website work, decks,
social assets, documentation templates, and exported brand material.

## Core rule

Vanguard leads. Athelas explains.

- Use **Vanguard** for the wordmark, display headlines, section headings,
  navigation, controls, short labels, and status names.
- Use **Athelas** for introductions, explanatory copy, onboarding, empty-state
  guidance, editorial captions, and longer prose.
- Use **System Mono** only for technical values such as timestamps, counters,
  identifiers, diagnostics, and code.
- Keep SF Symbols for icons. Do not replace symbols with font glyphs.

Do not introduce another brand display or text family. A fallback used during
development must be visibly labelled as a missing-font preview and must never
ship as if it were Athelas or Vanguard.

## Default style map

| Token | Family | Preferred cut | Purpose |
| --- | --- | --- | --- |
| `brand.display.hero` | Vanguard | ExtraBold or Black | Hero and campaign statement |
| `brand.display.title` | Vanguard | Bold | Page and major section titles |
| `brand.ui.label` | Vanguard | Medium or SemiBold | Navigation, buttons, compact labels |
| `brand.text.intro` | Athelas | Regular | Introductory and supporting statement |
| `brand.text.body` | Athelas | Regular | Explanatory and editorial text |
| `brand.text.emphasis` | Athelas | Bold or Italic | Short semantic emphasis only |
| `product.data.mono` | System Mono | Regular or Medium | Technical data and stable-width numerals |

The brand pairing should normally have one dominant level per composition.
When both families share a lockup, start with the Athelas level at roughly 40%
of the Vanguard cap-height and adjust optically.

## Exact font identity

The canonical spelling is **Athelas**, not “Atelas”. The locally verified
macOS PostScript names are:

- `Athelas-Regular`
- `Athelas-Bold`
- `Athelas-Italic`
- `Athelas-BoldItalic`

The exact Vanguard family and PostScript names must be read from the licensed
original font files. Do not guess them from the marketing family name, and do
not bind application code to invented names.

## Native app embedding gate

The SwiftUI/AppKit implementation must not claim this standard is active until
all of the following are complete:

1. Obtain the original Vanguard files and the required Athelas files with
   explicit rights for macOS app embedding and distribution.
2. Record the permitted channels and redistribution terms in
   `docs/release/dependency-and-brand-inventory.md` without committing private
   purchase records or license keys.
3. Add only the required cuts to the AppKitUI resource bundle and register the
   fonts from the bundle. Do not rely on a developer's local font installation.
4. Centralize SwiftUI and AppKit font construction in AppKitUI. UIModel must
   remain free of AppKit.
5. Fail clearly in development and packaging when a required font cannot be
   registered. Do not silently substitute a system face in release artifacts.
6. Re-measure all fit-sensitive panel, toast, onboarding, settings, and
   diagnostics layouts against the real font metrics.
7. Update AppKitUI fit tests and render-harness captures, then run
   `swift build --build-tests && swift test` without warnings.
8. Verify the packaged app on the oldest supported macOS version and on a clean
   user account that does not have the fonts installed.

Until this gate is complete, the current system-font product UI remains an
explicit technical interim state. Brand assets may use the pair only in an
authoring environment where both licensed originals are available and the
export verifies embedding or outlined glyphs.

## Review checklist

- Vanguard is the dominant signal layer; Athelas is the contextual layer.
- Long copy is not set in Vanguard and technical tables are not set in Athelas.
- Font identity is verified from the file metadata.
- No synthetic bold, italic, condensed, or extended transform is used.
- German glyphs, punctuation, figures, and required symbols are present.
- No truncation or layout regression is hidden by a fallback.
- Accessibility remains intact at supported zoom and contrast settings.
- Exported PDFs and graphics contain the expected fonts or approved outlines.

The Brand Bookmark remains the source for visual intent. This file is the
source for implementation and release acceptance.
