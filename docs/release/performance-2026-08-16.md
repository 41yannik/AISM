# Performance acceptance — 2026-08-16

## Reference artifact

- System: macOS 26.5.2 (25F84), Apple M2, 8 GB
- Bundle: `dist/AISessionMonitor.app`, 0.1.0 (1), Direct-Beta
- Source revision: `cf02e39874263593b7934df1d03697e8cb3fa985`
- Source state at packaging: clean
- Executable SHA-256:
  `68b7f097cc85c72be9b84e0f7e9be45ddf52597ea1fa0e9780389d5fc731d42c`
- Local stable signing identity; this is not Developer-ID acceptance
- Percentiles: nearest rank

All runs used isolated owner-only state, socket, settings and preferences. Test
events contained opaque synthetic identifiers and lifecycle metadata only.

## T8.1 — hook to visible UI

The signed app ran with its real panel visibly open. Forty
`UserPromptSubmit` events were sent through separate relay processes at 0.7 s
intervals. The opt-in timing log was mode `0600`.

- n = 40
- p50 = 6.893 ms
- p95 = 64.745 ms
- maximum = 139.981 ms
- target = p95 below 500 ms
- result = **pass**

## T8.3 — five-minute idle load, panel open

The reproducible `scripts/measure-idle-cpu.py` probe created three content-free
synthetic sessions (`working`, `needs-input`, `finished`), opened the panel via
its Accessibility surface, confirmed a visible AX window, warmed up for 60 s
and sampled 30 ten-second intervals with `proc_pid_rusage(2)`.

- n = 30
- CPU p50 = 0.03 %
- CPU p95 = 0.04 %
- CPU maximum = 0.04 %
- RSS start = 54.08 MiB
- RSS end = 35.00 MiB
- RSS minimum = 35.00 MiB
- RSS maximum = 54.08 MiB
- target = CPU p95 below 1 %, no steadily growing RSS
- result = **pass**

The two earlier panel-closed confirmation series remain 0.04 % and 0.05 % CPU
p95. The new open-panel series closes the missing comparison on the current
signed bundle; it does not replace the still-open keyboard, VoiceOver or
window-system matrix.

## T8.4 — relay process budget

Twenty process-start-inclusive runs were measured for each of valid, invalid
and oversized input against a nonexistent socket. A silent open stdin was
measured separately.

| Input | p50 | p95 | maximum |
|---|---:|---:|---:|
| valid | 7.349 ms | 12.734 ms | 13.576 ms |
| invalid | 7.143 ms | 9.712 ms | 11.882 ms |
| oversized | 11.713 ms | 12.201 ms | 18.273 ms |
| silent open stdin | — | — | 291.641 ms |

Every invocation stayed below the 1.25 s limit. Result: **pass**.

## Remaining R6 performance work

T8.2 AX-to-resolution and click-to-verified-target remains coupled to the
incomplete R4 host matrix. It cannot be closed from the Terminal-only slice or
from the unsupported VS Code pure-AX path.
