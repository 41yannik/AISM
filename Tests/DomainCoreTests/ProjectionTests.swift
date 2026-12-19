import XCTest
@testable import DomainCore

final class ProjectionTests: XCTestCase {

    private func makeSession(
        id: String = "s1",
        activity: ActivityState,
        attention: AttentionState = .seen,
        confidence: Confidence = .exact,
        lifecycle: Lifecycle = .live,
        changedAt: TimeInterval = 1_000_000,
        staleReason: StaleReason? = nil,
        staleSince: Date? = nil,
        hasProcessIdentity: Bool = false
    ) -> EffectiveSession {
        EffectiveSession(
            key: SessionKey(provider: "claude-code", providerSessionID: id),
            cwd: "/tmp/proj",
            tty: nil,
            parentPID: nil,
            processTree: [],
            activity: activity,
            attention: attention,
            confidence: confidence,
            lifecycle: lifecycle,
            activityChangedAt: Date(timeIntervalSince1970: changedAt),
            lastObservedAt: Date(timeIntervalSince1970: changedAt),
            closedAt: lifecycle == .closed ? Date(timeIntervalSince1970: changedAt) : nil,
            staleReason: staleReason,
            staleSince: staleSince,
            hasProcessIdentity: hasProcessIdentity
        )
    }

    /// Fixture anchor: symbols are age-aware since the "inaktiv" relabel, so
    /// every symbol assertion states the observation instant explicitly.
    private let symbolNow = Date(timeIntervalSince1970: 1_000_000)

    func testDecayedWorkingUsesUncertainSymbol() {
        XCTAssertEqual(
            StatusSymbol.symbol(
                for: makeSession(activity: .working, confidence: .heuristic), now: symbolNow),
            "🔴?")
        XCTAssertEqual(
            StatusSymbol.symbol(
                for: makeSession(activity: .working, confidence: .unknown), now: symbolNow),
            "⚪?")
    }

    func testSymbolTableMatchesSpec() {
        func symbol(_ session: EffectiveSession) -> String {
            StatusSymbol.symbol(for: session, now: symbolNow)
        }
        XCTAssertEqual(symbol(makeSession(activity: .working)), "🔴")
        XCTAssertEqual(symbol(makeSession(activity: .needsInput(.permission))), "🟡")
        XCTAssertEqual(symbol(makeSession(activity: .turnFinished, attention: .unseen)), "🟢")
        XCTAssertEqual(symbol(makeSession(activity: .turnFinished, attention: .seen)), "🟢")
        XCTAssertEqual(symbol(makeSession(activity: .idle)), "🟢")
        XCTAssertEqual(symbol(makeSession(activity: .unknown)), "⚪?")
        XCTAssertEqual(symbol(makeSession(activity: .error)), "⚠️")
    }

    func testAgedFinishedSessionUsesInactiveSymbol() {
        let policy = ProjectionPolicy()
        let fresh = symbolNow.addingTimeInterval(policy.finishedInactiveAfter - 1)
        let aged = symbolNow.addingTimeInterval(policy.finishedInactiveAfter)
        let session = makeSession(activity: .turnFinished, attention: .seen)
        XCTAssertEqual(StatusSymbol.symbol(for: session, now: fresh), "🟢")
        XCTAssertEqual(StatusSymbol.symbol(for: session, now: aged), "🟣")
        // Attention is acknowledgement, not a separate age clock.
        let unseen = makeSession(activity: .turnFinished, attention: .unseen)
        XCTAssertEqual(StatusSymbol.symbol(for: unseen, now: aged), "🟣")
        // Uncertainty still beats the age statement.
        let staleAged = makeSession(activity: .turnFinished, lifecycle: .stale)
        XCTAssertEqual(StatusSymbol.symbol(for: staleAged, now: aged), "⚪?")
    }

    func testStaleAlwaysShowsUncertainSymbol() {
        let staleWorking = makeSession(activity: .working, lifecycle: .stale)
        XCTAssertEqual(StatusSymbol.symbol(for: staleWorking, now: symbolNow), "⚪?")
        let staleNeedsInput = makeSession(activity: .needsInput(.permission), lifecycle: .stale)
        XCTAssertEqual(StatusSymbol.symbol(for: staleNeedsInput, now: symbolNow), "⚪?")
        let staleError = makeSession(activity: .error, lifecycle: .stale)
        XCTAssertEqual(StatusSymbol.symbol(for: staleError, now: symbolNow), "⚪?")
    }

    func testVisibleSortedHidesClosedAndOrdersBySpec() {
        let sessions = [
            makeSession(id: "a", activity: .idle),
            makeSession(id: "b", activity: .working),
            makeSession(id: "c", activity: .needsInput(.question), attention: .unseen),
            makeSession(id: "d", activity: .turnFinished, attention: .unseen),
            makeSession(id: "e", activity: .error),
            makeSession(id: "f", activity: .working, lifecycle: .stale),
            makeSession(id: "g", activity: .turnFinished, lifecycle: .closed),
        ]
        // Anchor now to the fixture timestamps so the age clocks stay out of
        // this test: it is about rank order, not about ageing.
        let now = Date(timeIntervalSince1970: 1_000_000)
        let ids = SessionSort.visibleSorted(sessions, now: now).map(\.key.providerSessionID)
        XCTAssertEqual(ids, ["c", "e", "d", "b", "a", "f"])
    }

    func testSortIsDeterministicForEqualRanks() {
        let sessions = [
            makeSession(id: "x", activity: .working, changedAt: 1_000_000),
            makeSession(id: "y", activity: .working, changedAt: 1_000_000),
        ]
        let first = SessionSort.visibleSorted(sessions).map(\.key.providerSessionID)
        let second = SessionSort.visibleSorted(sessions).map(\.key.providerSessionID)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first, ["x", "y"])
    }

    func testStaleNeedsInputDoesNotSortAsTopPriority() {
        // Safety: an untrusted (stale) session must never jump to the top of
        // the panel just because its last-known activity was needsInput.
        let a = makeSession(id: "a", activity: .needsInput(.permission), attention: .unseen)
        let b = makeSession(id: "b", activity: .needsInput(.permission), attention: .unseen, lifecycle: .stale)
        let ids = SessionSort.visibleSorted([a, b]).map(\.key.providerSessionID)
        // The live needsInput session sorts first; the stale one lands in the
        // unknown/stale bucket, not the needsInput bucket.
        XCTAssertEqual(ids, ["a", "b"])
        XCTAssertEqual(SessionSort.rank(b), 4)
    }

    func testProcessMissingStaleHiddenAfterHideWindow() {
        let since = Date(timeIntervalSince1970: 2_000_000)
        let session = makeSession(
            activity: .working,
            lifecycle: .stale,
            staleReason: .processMissing,
            staleSince: since)
        let policy = ProjectionPolicy()
        let hidden = SessionSort.visibleSorted(
            [session], now: since.addingTimeInterval(91), policy: policy)
        XCTAssertTrue(hidden.isEmpty)
        // Boundary: age == processMissingHideAfter (90) is already hidden.
        let atBoundary = SessionSort.visibleSorted(
            [session], now: since.addingTimeInterval(90), policy: policy)
        XCTAssertTrue(atBoundary.isEmpty)
        XCTAssertNil(SessionSort.hiddenReason(session, now: since.addingTimeInterval(89)))
        XCTAssertEqual(SessionSort.hiddenReason(session, now: since.addingTimeInterval(90)), .processMissing)
    }

    func testProcessMissingStillVisibleBeforeHideWindow() {
        let since = Date(timeIntervalSince1970: 2_000_000)
        let session = makeSession(
            activity: .working,
            lifecycle: .stale,
            staleReason: .processMissing,
            staleSince: since)
        let stillVisible = SessionSort.visibleSorted(
            [session], now: since.addingTimeInterval(89), policy: ProjectionPolicy())
        XCTAssertEqual(stillVisible.count, 1)
        XCTAssertEqual(stillVisible[0].key.providerSessionID, "s1")
    }

    func testWakeStaleNeverHiddenByProcessMissingRule() {
        let since = Date(timeIntervalSince1970: 2_000_000)
        // With process identity, wake stays presentation-visible long-term;
        // processMissing hide window must not apply.
        let session = makeSession(
            activity: .working,
            lifecycle: .stale,
            staleReason: .wake,
            staleSince: since,
            hasProcessIdentity: true)
        let visible = SessionSort.visibleSorted(
            [session], now: since.addingTimeInterval(10_000), policy: ProjectionPolicy())
        XCTAssertEqual(visible.count, 1)
    }

    func testUnverifiableRecoveryStaleHiddenAfterHideWindow() {
        let since = Date(timeIntervalSince1970: 2_000_000)
        let session = makeSession(
            activity: .working,
            lifecycle: .stale,
            staleReason: .recovery,
            staleSince: since,
            hasProcessIdentity: false)
        let policy = ProjectionPolicy()
        let hidden = SessionSort.visibleSorted(
            [session],
            now: since.addingTimeInterval(policy.unverifiableStaleHideAfter + 1),
            policy: policy)
        XCTAssertTrue(hidden.isEmpty)
    }

    func testRecoveryStaleWithProcessIdentityStaysVisible() {
        let since = Date(timeIntervalSince1970: 2_000_000)
        let session = makeSession(
            activity: .working,
            lifecycle: .stale,
            staleReason: .recovery,
            staleSince: since,
            hasProcessIdentity: true)
        let visible = SessionSort.visibleSorted(
            [session],
            now: since.addingTimeInterval(10 * 60 * 60),
            policy: ProjectionPolicy())
        XCTAssertEqual(visible.count, 1)
    }

    func testClosedStillHiddenImmediately() {
        let session = makeSession(activity: .turnFinished, lifecycle: .closed)
        XCTAssertTrue(
            SessionSort.visibleSorted([session], now: Date(), policy: ProjectionPolicy()).isEmpty)
    }
}
