# LifecycleKit

LifecycleKit turns wake and process-liveness observations into ordinary `SessionEvent` values. It depends only on DomainCore; persistence and UI remain outside the module.

`LifecycleCoordinator` tracks the PID-plus-start-time `ProcessIdentity`, applies a grace period before ending a missing process and invalidates previous missing-state when the process identity changes. Wake marks live sessions stale before reconciliation. `LibprocProcessProbe` is the macOS glue used by the executable; the coordinator itself is deterministic and fixture-tested.

All output re-enters `SessionStore.apply`, so lifecycle events use the same reducer, ordering and persistence path as hook events.

## End-detection policy (TTLs)

Normative product policy lives in [session-end-detection.md](../architecture/session-end-detection.md). LifecycleKit (and projections) consume these fields; product defaults:

| Field | Default | Meaning |
|---|---|---|
| `processMissingToStale` | **60 s** | Process probe miss grace before `stale(processMissing)` |
| `staleToEndedByReconciliation` | **5 min** | Age in `stale(processMissing)` before ended by reconciliation |
| `processMissingHideAfter` | **90 s** | Presentation hide only (panel/counts); state may still be `stale` |
| `unverifiableStaleToEnded` | **4 h** | End when stale and no process identity |
| `unverifiableStaleHideAfter` | **30 min** | Presentation hide when stale and unverifiable |
| `localRosterMissingToStale` | **60 s** | Roster-readable key absence grace before `stale(processMissing)` |
| `windowGoneAloneNeverEnds` | **true** | Window loss alone never ends a session |
| `agentProcessIsLivenessSubject` | **true** | Probe the agent process, not the parent shell/editor |

Hide (90 s for process-missing) and end (5 min for process-missing reconciliation) are separate clocks. See the policy doc for the full state machine.
