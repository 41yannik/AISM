import Foundation

/// UI table from spec section 3. Colors are never the only carrier of
/// information; the symbols here are paired with text labels in the UI layer.
public enum StatusSymbol {
    public static func symbol(
        for session: EffectiveSession,
        now: Date = Date(),
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> String {
        // Stale or unknown must never look confident.
        if session.lifecycle == .stale { return "⚪?" }
        if session.confidence == .unknown { return "⚪?" }
        if session.confidence == .heuristic, session.activity == .working { return "🔴?" }
        // Background agent work behind a finished main turn. Checked before
        // the inactive relabel: a fresh append is current evidence and beats
        // any age statement, but it stays behind the uncertainty exits above.
        if SessionSort.isBackgroundActive(session, now: now, policy: policy) { return "🔵" }
        // Aged-out finish: same claim as 🟢, but visibly not a fresh result.
        // Deliberately after the uncertainty exits, so unknown evidence keeps
        // winning over an age statement.
        // A finish behind background work whose completion nothing verified
        // is a main-turn claim only; the "?" keeps it from reading as a
        // confident whole-session completion. Blockers keep their symbol.
        let completion =
            SessionSort.isBackgroundCompletionUnverified(
                session, now: now, policy: policy) ? "?" : ""
        if SessionSort.isInactive(session, now: now, policy: policy) { return "🟣" + completion }
        switch session.activity {
        case .working: return "🔴"
        case .needsInput: return "🟡"
        case .turnFinished: return "🟢" + completion
        case .idle: return "🟢" + completion
        case .error: return "⚠️"
        case .unknown: return "⚪?"
        }
    }
}

/// Urgency ordering used by the CLI and diagnostics: action required, ready,
/// working, unknown/stale, inactive. The panel rail does NOT use it: it follows
/// `PanelOrdering` in UIModel (finished first, inactive last), on purpose.
/// Closed sessions are hidden immediately.
/// processMissing stale is presentation-hidden after `processMissingHideAfter`.
public enum SessionSort {
    /// A finished turn, or an idle claim that followed a prompt. Prompted idle
    /// is presented as "fertig", so it rests, ages and hides on the same
    /// clocks; otherwise a recovered row would claim a fresh finish forever.
    public static func presentsFinishedTurn(_ session: EffectiveSession) -> Bool {
        switch session.activity {
        case .turnFinished: return true
        case .idle: return session.firstPromptAt != nil
        case .working, .needsInput, .error, .unknown: return false
        }
    }

    /// True when a live, known-finished session has aged past
    /// `finishedRestAfter`. By construction this never matches working,
    /// needsInput or error (see `presentsFinishedTurn`).
    ///
    /// Attention remains available to the UI while the row is presented, but
    /// it does not stop the lifecycle-independent age clock. Otherwise an
    /// unattended finished chat could remain on the rail forever.
    public static func isResting(
        _ session: EffectiveSession,
        now: Date,
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> Bool {
        session.lifecycle == .live
            && presentsFinishedTurn(session)
            && now.timeIntervalSince(session.activityChangedAt) >= policy.finishedRestAfter
    }

    /// True when a live, known-finished session has aged past
    /// `finishedInactiveAfter` and is therefore presented as "inaktiv" rather
    /// than "fertig". Presentation only: the store is untouched, the claim
    /// stays `.turnFinished`, and any new evidence moves `activityChangedAt`,
    /// so the row is back to "fertig"/"arbeitet" in the same projection tick.
    ///
    /// Guards are identical to `isResting`, so this never matches working,
    /// needsInput or error. Seen and unseen finishes use the same age clock;
    /// attention is an acknowledgement facet, not liveness evidence.
    ///
    /// By construction `isInactive` implies `isResting`
    /// (`finishedInactiveAfter` > `finishedRestAfter`), which is why the rank
    /// band needs no separate case.
    public static func isInactive(
        _ session: EffectiveSession,
        now: Date,
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> Bool {
        session.lifecycle == .live
            && presentsFinishedTurn(session)
            && now.timeIntervalSince(session.activityChangedAt) >= policy.finishedInactiveAfter
    }

    /// True when the main turn is finished but a sub-agent transcript of this
    /// session appended within `backgroundActiveWindow`: agent work is still
    /// running in the background, so presenting plain "fertig" would hide it.
    ///
    /// Presentation only, like `isInactive`: the stored claim stays
    /// `.turnFinished` and nothing here writes state. Deliberately no
    /// attention guard — an unseen finish with running background work is
    /// MORE truthfully described as "Hintergrundarbeit", and the unseen
    /// badge is carried by attention, not by this label. Working, needsInput
    /// and error are untouched by construction (activity must be
    /// `.turnFinished`), so a blocker can never be papered over by background
    /// noise, and stale/unknown exits keep winning wherever this is checked.
    public static func isBackgroundActive(
        _ session: EffectiveSession,
        now: Date,
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> Bool {
        guard let backgroundAt = session.backgroundActivityAt else { return false }
        // Bounded on BOTH sides: a stamp far in the future (clock correction,
        // restored file) is not fresh evidence, it is no evidence, and an
        // upper bound alone would keep the claim alive until the wall clock
        // catches up with the bogus date.
        let age = now.timeIntervalSince(backgroundAt)
        return session.lifecycle == .live
            && session.activity == .turnFinished
            && age >= -ProjectionPolicy.backgroundClockSkewTolerance
            && age <= policy.backgroundActiveWindow
    }

    /// True when background work was observed behind the ended main turn
    /// and nothing verified its completion, once the fresh-activity window
    /// (`isBackgroundActive`) no longer applies. Separates main-turn
    /// completion (the stored `.turnFinished`, still true) from whole-session
    /// completion (unknown). Presentation only, like `isBackgroundActive`.
    ///
    /// It qualifies, never replaces: the primary state stays finished,
    /// inactive, needs-input or error, so blocker semantics and attention are
    /// untouched. A working turn is not qualified (it claims no completion),
    /// nor is a stale or non-live root (root liveness wins). A fact dated
    /// beyond the skew tolerance is no evidence about the present.
    public static func isBackgroundCompletionUnverified(
        _ session: EffectiveSession,
        now: Date,
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> Bool {
        guard let observedAt = session.backgroundCompletionUnverifiedAt,
            session.lifecycle == .live,
            session.confidence != .unknown,
            now.timeIntervalSince(observedAt) >= -ProjectionPolicy.backgroundClockSkewTolerance,
            !isBackgroundActive(session, now: now, policy: policy)
        else { return false }
        switch session.activity {
        case .turnFinished, .needsInput, .error: return true
        case .idle: return presentsFinishedTurn(session)
        case .working, .unknown: return false
        }
    }

    public static func rank(
        _ session: EffectiveSession,
        now: Date = Date(),
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> Int {
        if session.lifecycle == .stale { return 4 }
        // Resting finished sessions drop into the idle/stale bucket so fresh
        // finishes stay above aged ones without inventing a new rank band.
        // Fresh background work suspends the drop: the age statement is
        // contradicted by a sub-agent that is demonstrably still appending.
        if isResting(session, now: now, policy: policy),
            !isBackgroundActive(session, now: now, policy: policy)
        {
            return 4
        }
        switch session.activity {
        case .needsInput, .error: return 0
        case .turnFinished: return 1
        case .working: return 2
        case .unknown: return 3
        case .idle: return presentsFinishedTurn(session) ? 1 : 4
        }
    }

    public static func visibleSorted(
        _ sessions: [EffectiveSession],
        now: Date = Date(),
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> [EffectiveSession] {
        sessions
            .filter { shouldPresent($0, now: now, policy: policy) }
            .sorted { lhs, rhs in
                let lhsRank = rank(lhs, now: now, policy: policy)
                let rhsRank = rank(rhs, now: now, policy: policy)
                if lhsRank != rhsRank { return lhsRank < rhsRank }
                if lhs.activityChangedAt != rhs.activityChangedAt {
                    return lhs.activityChangedAt > rhs.activityChangedAt
                }
                return lhs.key.storageKey < rhs.key.storageKey
            }
    }

    /// Presentation filter only; does not mutate state. Answers "is this
    /// session still current", which is what the diagnostic CLI needs. The
    /// stricter product rule for the rail and the menu bar lives in UIModel.
    public static func shouldPresent(
        _ session: EffectiveSession,
        now: Date = Date(),
        policy: ProjectionPolicy = ProjectionPolicy()
    ) -> Bool {
        hiddenReason(session, now: now, policy: policy) == nil
    }

    public enum HiddenReason: String, Sendable {
        case closed, finishedTimeout, confirmedProcessLoss, processMissing, unverifiable, expired
    }

    /// The CLI and the UI share the same boundaries and evaluation order.
    public static func hiddenReason(
        _ session: EffectiveSession, now: Date, policy: ProjectionPolicy = ProjectionPolicy()
    ) -> HiddenReason? {
        if session.lifecycle == .closed { return .closed }
        if session.lifecycle == .live,
            presentsFinishedTurn(session),
            now.timeIntervalSince(session.activityChangedAt) >= policy.finishedHideAfter,
            !isBackgroundActive(session, now: now, policy: policy)
        {
            return .finishedTimeout
        }
        if session.lifecycle == .stale, session.hasConfirmedProcessLoss { return .confirmedProcessLoss }
        if session.lifecycle == .stale,
            session.staleReason == .processMissing,
            let since = session.staleSince,
            now.timeIntervalSince(since) >= policy.processMissingHideAfter
        {
            return .processMissing
        }
        // Unverifiable stale: wake/recovery (or any non-processMissing stale)
        // without process identity hides after unverifiableStaleHideAfter.
        if session.lifecycle == .stale,
            session.staleReason != .processMissing,
            !session.hasProcessIdentity,
            let since = session.staleSince,
            now.timeIntervalSince(since) >= policy.unverifiableStaleHideAfter
        {
            return .unverifiable
        }
        // Expiry-stale backstop: FusionEngine's reason==.expired demotion
        // yields lifecycle==.stale with no StaleReason (staleSince is nil).
        // Previously matched no hide rule and sat gray forever. Same "unklar"
        // claim as unverifiable stale, so the same 30 min clock, based on
        // lastObservedAt because this path has no staleSince.
        if session.lifecycle == .stale,
            session.staleReason == nil,
            session.fusionDecision.reason == .expired,
            now.timeIntervalSince(session.lastObservedAt) >= policy.unverifiableStaleHideAfter
        {
            // An open Codex rollout confirms the session still exists, even
            // when no status witness is fresh enough to claim working. Keep
            // the expired/uncertain row only while that separate proof lasts.
            if let presence = session.verifiedOpenRolloutAt {
                let age = now.timeIntervalSince(presence)
                if age >= 0, age <= policy.localStoreConfidenceDecay { return nil }
            }
            return .expired
        }
        return nil
    }
}
