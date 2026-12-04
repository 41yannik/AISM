# CorrelationCore

CorrelationCore is the pure ranking layer between session evidence and redacted window candidates. It imports DomainCore and never calls Accessibility APIs.

`CorrelationScorer` uses exact session/process/ancestor evidence before heuristic workspace and project-name evidence. Contradictions are hard negatives. Insufficient margins produce `ambiguous`; incomplete host scans cannot yield a navigable heuristic-only winner. Equal scores are ordered by opaque `WindowToken` only for deterministic diagnostics.

The result is a `WindowResolution` value (`unique`, `ambiguous`, `unavailable`). It contains no raw title or AX object and is kept live in memory only.
