# Session persistence and quit acceptance, 2026-12-12

## Scope and decision

Keep the published v0.1.0 pre-release separate from the development build.
Measure logical snapshot volume and verify that a stopped host does not collect
new sessions. Leave the schema and the 24-hour closed-session retention intact.
Publish memory updates immediately. Group routine updates for 30 seconds and
upgrade critical transitions to the existing 250 ms window. Drain accepted
host overflow and flush on orderly shutdown. A crash can lose recent routine
freshness. Startup must keep recovered state stale until confirmed.

## Reproduction

Run `swift test --filter testRoutineWriteVolumeReplay`.
The test uses two independent stores and the same synthetic start followed
by 40 tool completions at 250 ms intervals. It flushes both stores after
the start and at the end and compares their final snapshots. It counts
encoded JSON bytes using the production formatting and date strategy.

| Policy | Saves including start and final flush | Encoded bytes |
|---|---:|---:|
| Published routine window, 3 seconds | 5 | 14,073 |
| Candidate routine window, 30 seconds | 2 | 5,019 |

In a second check, two isolated headless receivers ran the published
executable (source revision `865361f1`) and the development executable.
Both used separate temporary homes, sockets, preferences and state files,
with local sources disabled. The same candidate relay sent one synthetic
start followed by 36 PostToolUse events at one-second intervals to each.
The observer sampled file identity and size each second and after SIGTERM.
It also read the host process disk write counter before shutdown.

| Receiver | Observed replacements after start, including quit | Summed file sizes | Process disk write delta before quit |
|---|---:|---:|---:|
| Published | 10 | 38,263 B | 53,248 B |
| Candidate | 2 | 10,193 B | 8,192 B |

Both final files contained 5,274 bytes. Both receivers exited with status 0.
Sampling can miss intermediate replacements. The process counter includes
other writes and filesystem accounting. Neither check measures physical
SSD wear, predicts long-running workloads or establishes CPU savings.

## Quit and restart

With no listener, one synthetic hook produced a 390-byte queue file with
the published helper and no file with the candidate. A separate live run
accepted 17 concurrent synthetic sessions, then 17 after restart. A hook
between runs left the state unchanged and did not reappear after restart.
This run did not hold all socket workers busy. A timeout, exhausted worker
pool or a quit between a successful probe and delivery can lose an event.
The helper must not persist a fallback copy. The running host still queues
accepted overflow. Older helpers can leave legacy queues for startup recovery.

Regression tests cover failed shutdown saves and early pipe closure. If the
final save fails, the host keeps the claimed overflow for recovery on restart.
A successful save removes only the claimed batch. The status-line helper waits
for a wrapped command to finish even if the command closes its input early.

Before a stable release, exercise a real provider session across quit and relaunch,
including custom socket installations, and compare long-running CPU and
write volume at representative session counts. Keep multi-account enablement
behind [per-client isolation checks](../architecture/b1-account-root-isolation-2026-10.md).
