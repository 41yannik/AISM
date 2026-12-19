import Foundation
import DomainCore

/// Which sessions the signal surfaces show: the rail, the board and the
/// menu-bar counter.
///
/// Stricter than `SessionSort.shouldPresent`, which answers the broader
/// question "is this session still current" and drives the diagnostic CLI. A
/// session hidden here still exists, is still tracked, and is still listed by
/// `aism status` — otherwise a user could not tell "AISM never saw it" from
/// "AISM is not showing it".
public enum SignalVisibility {

    /// A session earns a signal once it has carried work. Until then it is an
    /// open prompt nobody has typed into, and counting it would make the rail
    /// claim activity that does not exist.
    ///
    /// Both conditions are required. `firstPromptAt == nil` alone would also
    /// hide every session recovered from state written before that field
    /// existed; `idle` alone would hide a session that legitimately went idle
    /// after working. Together they match only "started, never used".
    public static func carriesSignal(_ session: EffectiveSession) -> Bool {
        !(session.firstPromptAt == nil && session.activity == .idle)
    }

    /// Callers supply the same separate or aggregated records as the panel.
    /// Hidden sessions contribute counts only, without session IDs or paths.
    public static func counts(
        records: [SessionRecordV3], mode: FusionRolloutMode, now: Date,
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> [String: [String: Int]] {
        var counts: [String: [String: Int]] = [:]
        for record in records {
            let session: EffectiveSession
            switch mode {
            case .legacy, .shadow: session = SessionProjector.projectLegacy(record, now: now, policy: policy)
            case .fusion: session = SessionProjector.project(record, now: now, policy: policy)
            }
            let reason =
                SessionSort.hiddenReason(session, now: now, policy: policy)?.rawValue
                ?? (carriesSignal(session) ? "visible" : "unusedPrompt")
            let provider = AIProviderCatalog.canonicalID(session.key.provider) ?? "unknown"
            counts[provider, default: [:]][reason, default: 0] += 1
        }
        return counts
    }

    public static func filter(_ sessions: [EffectiveSession]) -> [EffectiveSession] {
        sessions.filter(carriesSignal)
    }
}
