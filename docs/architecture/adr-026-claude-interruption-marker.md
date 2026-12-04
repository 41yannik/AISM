# ADR-026: Claude's interruption marker is compared, never kept

**Status:** Accepted 2026-11-25 (owner decision)
**Scope:** `TranscriptTail`, Claude Code transcripts only.

## Context

ESC in Claude Code sends no hook. The transcript gains one user line that holds only a fixed marker. AISM read it as a new user turn, so the session kept showing "arbeitet" for up to 10 minutes. On 2026-11-25 local transcripts held 122 such lines: user type, one text block, `isSidechain` false, text exactly one of two strings. Few of them carry a structural flag.

## Decision

`TranscriptTail` compares the text of a user line that consists of exactly one text block with two constants, `[Request interrupted by user]` and `[Request interrupted by user for tool use]`. The result is a boolean; the text is not kept, logged, relayed or stored. Any other shape or wording is treated as before. `ContentKeyReadSweepTests` allows exactly this one read.

A match emits `localTurnInterrupted`, which sets the existing state `needsInput(.interrupted)`. It is not "fertig": the task did not complete. The event kind is never persisted, so no migration is needed.

## Limits

A user who sends exactly one of the two strings as a prompt is shown as interrupted until the next event. If Claude Code changes the wording, the old behaviour returns.

ESC within 10 seconds of a hook event shows after those 10 seconds: a fresh hook outranks a local file by rule. ESC at a permission prompt keeps showing the permission until exact evidence arrives or its TTL ends, because only exact evidence retracts a blocking state (`SensorFusion.supersedes`). Both are safe directions: the session still asks for attention.
