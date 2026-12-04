# Provider marks

No product surface shows a provider mark since the Session Deck was
dropped on 2026-10-23 ([ADR-024](../architecture/adr-024-session-deck.md),
rejected); its cards were the only one, and the `ProviderMark` loader and
its inventory test went with it. The rule below stays for any future
surface that wants a mark. A
vendor mark is a third-party trademark, so it follows the same rule as font
files (AGENTS.md rule 11): no file enters the repository before a documented
licence check that the owner signed.

## Rule

A mark enters `Sources/AppKitUI/Resources/` only with one row in the table
below. The row names:

- the vendor and the `AIProviderCatalog` id it covers,
- the source URL of the vendor's official brand resource,
- the licence or brand-guideline clause that permits use "to indicate an
  integration" or an equivalent,
- the retrieval date,
- the permitted colours and the forbidden alterations,
- the owner's sign-off (name and date).

A vendor whose guidelines forbid third-party use, or whose guidelines could
not be found, gets no file and keeps the monogram. The commit that adds a
mark names the approval in one line, for example "marks approved:
Anthropic, OpenAI".

## Asset format

Vector PDF, two files per catalog id, flat in `Sources/AppKitUI/Resources/`
because `.process("Resources")` flattens subdirectories:

- `mark-<id>-mono.pdf`: single colour, loaded as a template image and drawn
  in the secondary text colour.
- `mark-<id>-color.pdf`: the vendor's colours.

A surface that shows marks looks the file up through
`L10n.resourceBundle` and draws the monogram when it is missing: the first letters of the first two words of the
provider's display name ("Claude Code" is CC), or the first two letters of
a one-word name ("Codex" is CO). A provider outside the catalog shows "?".

## Approved marks

A surface that ships a mark also ships a test that parses the rows
between the markers strictly. Every line there is the header, the separator or a complete row of eight
cells (a pipe inside a cell is written `\|`):

- the canonical catalog id in backticks, once per table,
- the vendor exactly as `AIProviderCatalog` names it,
- an https source URL with a host,
- a permitting clause and the colours, no placeholder ("-", "TBD", "TODO",
  "n/a", "none"),
- a real calendar retrieval date as `YYYY-MM-DD`,
- the forbidden alterations, non-empty ("none" is allowed),
- the sign-off as the signer's name followed by a `YYYY-MM-DD` date; a name
  that contains a role or state word such as "Owner", "pending" or
  "approved" does not count as a signature.

A malformed or unsigned row fails the test, and so does a `mark-*.pdf` file
without a row or a row without both files.

<!-- approved-marks:begin -->
| Catalog id | Vendor | Source URL | Permitting clause | Retrieved | Colours | Forbidden alterations | Owner sign-off |
|---|---|---|---|---|---|---|---|
<!-- approved-marks:end -->

No row is signed yet, so no mark ships.

## Candidates

Checked first once the owner asks for it: Anthropic (`claude-code`), OpenAI
(`codex`), Google (`gemini-cli`, `antigravity`), xAI (`grok`). All other
catalog providers keep the monogram until someone checks their guidelines.
