# AdapterCore

AdapterCore defines the value contracts around Accessibility hosts and keeps host-specific facts out of AppCore. It depends on DomainCore and CorrelationCore, but not AppKit or ApplicationServices.

- `HostWindowAdapter` enumerates redacted candidates and raises an opaque `WindowToken`.
- `WindowCandidateBuilder` is the title privacy choke point: a raw title may be inspected for a normalized workspace hint, then is discarded; only a fixed-length hash survives.
- `CapabilityDetection` degrades unknown host versions conservatively.
- `NavigationPlanner` requires a fresh, unique resolution.
- `NavigationVerifier` confirms host and token before allowing `markSeen`.

Timeouts, denied trust, unsupported attributes and missing registry entries are typed failure states, never guessed successes.
