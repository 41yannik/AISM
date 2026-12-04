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

    public static func filter(_ sessions: [EffectiveSession]) -> [EffectiveSession] {
        sessions.filter(carriesSignal)
    }
}
