# Persistence module

Versioned, atomic, crash-safe storage of the monitor state as a single JSON file — with a corrupt-file backup so a damaged file can never wedge startup.

**Layer:** Headless core  |  **Links AppKit:** no
**Depends on:** DomainCore  |  **Used by:** SessionStoreKit, ServerHost, AppCore, AppKitUI
**Source:** `Sources/Persistence/`  |  **Tests:** `Tests/PersistenceTests/`

## Why it exists

The app must survive restarts, crashes and sleep/wake without losing track of sessions and without ever presenting a corrupt or version-incompatible file as truth. Persistence isolates that behind one protocol. It only encodes `MonitorState` status metadata; process-local WindowBindings are explicitly omitted.

## Public API

```swift
public protocol StatePersisting: Sendable {
    func loadForWriter() -> MonitorState?
    func save(_ state: MonitorState) throws
    func clearRetainedSessionData() throws
}

public struct FileStateStore: StatePersisting {
    public let fileURL: URL
    public init(fileURL: URL)
    public func inspect() -> InspectionResult
    public func loadForWriterChecked() -> WriterLoadResult
    public func save(_ state: MonitorState) throws
    public func clearRetainedSessionData() throws
}
```

- **`StatePersisting`** — the injectable seam. Tests pass an in-memory double; production passes `FileStateStore`. Being a protocol keeps `SessionStore` testable without a real disk.
- **`inspect()`** — strictly read-only for `aism status`; decodes/migrates in memory and never creates a backup.
- **`loadForWriterChecked()`** — writer recovery with an explicit none/loaded/repaired/recovered-empty/failed channel. V1–V5 files are copied to `state.v<N>-backup-<uuid>.json` before migration; corrupt or unreadable files are quarantined to `state.corrupt-<uuid>.json`; a file from a newer AISM is moved byte-identically to `state.newer-schema-v<N>-<uuid>.json` and reported as `newerSchemaQuarantined` so the empty start is explained rather than mistaken for damage. A file with individually invalid sessions is repaired instead: sessions whose own identity is untrustworthy are dropped, sessions with merely unusable metadata are sanitized and kept, the rest load unchanged, and the pre-repair file is backed up to `state.repaired-<uuid>.json`. Dropped sessions and quarantines remain visible as historical recovery facts in diagnostics, but do not degrade current persistence after writes are healthy again. If a backup/copy/move fails, startup stops before any overwrite. After every backup, `BackupRetentionPolicy` prunes older sidecars of the same kind beyond the newest five (best effort, never the live file, never the backup just written, never a symlink or another user's file).
- **`save()`** — hardens the directory to `0700`, writes with `.atomic`, then requires `0600` on the file.
- **`clearRetainedSessionData()`** — removes only this state's migration/quarantine/newer-schema sidecars (every `BackupRetentionPolicy.Kind`) plus the owned diagnostic logs, then atomically stores an empty state; unrelated sibling files are preserved.
- **`BackupRetentionPolicy`** — pure selection: which sidecar names belong to this state file (`kind(ofSidecar:stem:)`) and which to prune so that at most `keepPerKind` (5) of each kind remain (`namesToPrune`). Newest by modification date survive, ties fall back to the name, protected names are never returned. The file-system walk and the ownership/symlink checks stay in `FileStateStore`.

## How it fits in

`FileStateStore` is constructed with the real state path (`~/Library/Application Support/AISessionMonitor/state.json`) and handed to [session-store-kit.md](session-store-kit.md), which owns all reads/writes. [server-host.md](server-host.md) wires the two together; the `aism status` command (see [cli-aism.md](cli-aism.md)) also reads directly through a `FileStateStore`.

## Invariants & gotchas

- **Fail closed on damage, fail partial on one bad session.** Whole-file damage (unknown schema, unreadable bytes, an overflowed `appliedSequence`, a corrupt event FIFO) is still quarantined before an empty state starts — there is nothing partial to salvage there. A session that fails to decode at all, or decodes but fails a per-session guard, drops only that session; every other session in the file loads normally, and the pre-repair file is backed up (`state.repaired-<uuid>.json`) before the live file can be overwritten with the repaired state. A failed quarantine/legacy/repair backup aborts writer startup and preserves the original.
- **The session cap is one constant and one policy on both sides.** `SessionCapPolicy.maxSessions` (2048) bounds what is written and what is loaded. The writer (`SessionStore`) evicts before it persists: the oldest **ended** sessions first, then **stale-suspected** ones (any `StaleReason`: their liveness is unverifiable by definition), never a live session from memory. If live sessions alone exceed the cap, the on-disk snapshot keeps the newest 2048 by `metadata.lastObservedAt` and the store counts the omission in `SessionCapDiagnostics`. The loader applies the same tiers to a file above the cap, reports the evicted keys separately as `cappedSessionKeys` (recovery reason `sessionCapExceeded`, or `invalidSessionsDroppedAndSessionCapExceeded` when an invalid session was dropped in the same load, so the UI never calls a valid evicted session invalid) and backs the original up like every other repair; it no longer quarantines the whole file. A file the writer saved never needs this repair. The format is unchanged.
- **A session dropped is not a session erased.** `StateMigrator.MigrationResult.repaired` names every dropped session key and, separately, every session whose metadata was sanitized and every valid session evicted for the cap; `FileStateStore` backs up the original bytes before returning it. Nothing about a repair deletes evidence, only removes it from the live, in-memory state.
- **Missing ≠ unreadable.** A file that simply doesn't exist is a clean first run (no backup); a file that exists but can't be read is treated as damage (backup).
- **Persistence primitive, not scheduling policy.** `save()` is atomic; the
  [SessionStore](session-store-kit.md) decides when to call it using
  revisioned write-behind. Orderly shutdown explicitly flushes before the
  writer lock is released.
- **No secrets by construction.** The store only ever encodes `MonitorState`; there is no code path that could write prompt/answer text.
- **Schema V6 is explicit.** V1–V5 migrate to V6; old process identities
  survive without invented ordering coordinates. New process evidence carries
  source, confidence, observation time and sequence, validated separately from
  activity. The original V5 file is backed up before writer migration. Older
  binaries require the pre-migration backup rather than V6 state.
- **A newer schema is preserved, not quarantined.** An older build that finds a
  file with `schemaVersion > currentSchemaVersion` moves it aside unchanged as
  `state.newer-schema-v<N>-<uuid>.json` (a rename, so the hash is the
  original's), starts with an empty state and reports
  `PersistenceRecovery.newerSchemaQuarantined`. The German diagnostics text
  says the file came from a newer AISM version, was kept unchanged under that
  name and that this version starts without the previous sessions. `aism
  status` names the file on stderr like a quarantine. Nothing is persisted
  about it beyond the sidecar itself; the format did not change.
- **Sidecars are bounded per kind.** Each legacy, repaired, corrupt and
  newer-schema copy is a full state file. After writing one, the store keeps
  the newest five of that kind and removes older ones of the same kind only;
  the kinds never compete, so a run of repairs cannot push out the one legacy
  backup an older build would need. Pruning is best effort and never fails a
  load. "Delete session data" still removes all of them.
- **Frozen fixtures, one per schema.** `Tests/PersistenceTests/Fixtures/`
  holds a synthetic, content-free `state-v1.json` … `state-v6.json` and a
  `state-v7-newer-schema.json`. `SchemaFixtureMatrixTests` loads every
  historical fixture into V6 and checks the shared invariants (two sessions,
  one working/live, one turnFinished/ended), what each version may and may not
  carry (no model before V5, no process provenance before V6), that adjacent
  versions agree on sessions, status and liveness, that no key or value is
  free text or a personal path, and that the writer backs each one up
  byte-identically under its version. Never copy a real state file there.
- **Model evidence remains explicit.** V2/V3/V4 migrate with model identity absent;
  migration never derives a model from the client. Existing V5 model evidence
  must be exact, bounded, canonically normalizable and carry valid sensor/order
  coordinates. Unusable model evidence, and a conflict built from unusable or
  equal claims, are discarded on their own: the session survives with no model
  identity, its key is reported as sanitized, and the discarded claim never
  raises `appliedSequence`. The value is never renormalized into what it
  "should" have been, since that identity was never observed. The pre-repair
  file is backed up for a sanitizing repair too.

## Tests

`Tests/PersistenceTests/` verifies round trips (including model and process evidence),
V1–V5 migration without invented model/process provenance (hand-built cases in
`MigrationTests`, frozen per-schema fixtures in `SchemaFixtureMatrixTests`),
read-only inspection, migration/quarantine failure channels, byte-identical
preservation of a newer-schema file, per-kind backup pruning
(`BackupRetentionPolicyTests`), field/bound normalization, permissions,
atomic writes and selective session-history deletion.
