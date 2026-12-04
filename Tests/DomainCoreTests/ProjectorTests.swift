import XCTest
@testable import DomainCore

final class ProjectorTests: XCTestCase {

    let base = Date(timeIntervalSince1970: 10_000)
    let key = SessionKey(provider: "claude-code", providerSessionID: "s1")

    func record(
        status: ProviderStatusEvidence?,
        liveness: LivenessAssessment = .live,
        attention: AttentionEvidence? = nil,
        binding: WindowBindingEvidence? = nil,
        history: [HistoryEntry] = []
    ) -> SessionRecordV2 {
        SessionRecordV2(
            identity: SessionIdentity(key: key, process: nil),
            evidence: SessionEvidence(
                providerStatus: status,
                liveness: LivenessEvidence(assessment: liveness, source: .hook, observedAt: base),
                attention: attention, windowBinding: binding,
                metadata: MetadataEvidence(
                    cwd: "/tmp/p", tty: nil, parentPID: nil,
                    processTree: [], lastObservedAt: base, closedAt: nil)),
            history: BoundedEventHistory(entries: history))
    }

    func hookStatus(_ activity: ActivityState, at: Date, terminal: Bool = false) -> ProviderStatusEvidence {
        ProviderStatusEvidence(
            activity: activity, source: .hook, confidence: .exact,
            observedAt: at, activitySince: at, ingestSequence: 1, terminal: terminal)
    }

    // MARK: Basics

    func testNoProviderStatusProjectsUnknown() {
        let effective = SessionProjector.project(record(status: nil), now: base)
        XCTAssertEqual(effective.activity, .unknown)
        XCTAssertEqual(effective.confidence, .unknown)
        XCTAssertEqual(effective.lifecycle, .live)
        XCTAssertEqual(effective.attention, .seen)  // no attention evidence reads as seen
    }

    func testFreshHookStatusProjectsExact() {
        let effective = SessionProjector.project(
            record(status: hookStatus(.working, at: base)), now: base.addingTimeInterval(5))
        XCTAssertEqual(effective.activity, .working)
        XCTAssertEqual(effective.confidence, .exact)
    }

    func testAXStatusNeverProjectsExact() {
        let ax = ProviderStatusEvidence(
            activity: .working, source: .ax, confidence: .heuristic,
            observedAt: base, activitySince: base,
            ingestSequence: 1, terminal: false)
        let effective = SessionProjector.project(record(status: ax), now: base)
        XCTAssertEqual(effective.confidence, .heuristic)
    }

    // MARK: Liveness dominates

    func testStaleSuspectedCapsConfidenceAndShowsStale() {
        let effective = SessionProjector.project(
            record(
                status: hookStatus(.working, at: base),
                liveness: .staleSuspected(reason: .wake, since: base)),
            now: base.addingTimeInterval(1))
        XCTAssertEqual(effective.lifecycle, .stale)
        XCTAssertNotEqual(effective.confidence, .exact, "stale must never look confident")
        XCTAssertEqual(effective.activity, .working, "liveness never invents a new activity")
    }

    func testEndedProjectsClosedWithTimestamp() {
        let endAt = base.addingTimeInterval(50)
        let effective = SessionProjector.project(
            record(
                status: hookStatus(.turnFinished, at: base, terminal: true),
                liveness: .ended(reason: .reconciliation, at: endAt)),
            now: base.addingTimeInterval(100))
        XCTAssertEqual(effective.lifecycle, .closed)
        XCTAssertEqual(effective.closedAt, endAt)
    }

    // MARK: Decay

    func testConfidenceDecaysExactToHeuristicToUnknown() {
        let record = record(status: hookStatus(.working, at: base))
        let policy = ProjectionPolicy()
        let fresh = SessionProjector.project(record, now: base.addingTimeInterval(10))
        XCTAssertEqual(fresh.confidence, .exact)
        let aged = SessionProjector.project(
            record, now: base.addingTimeInterval(policy.activityConfidenceDecay + 1))
        XCTAssertEqual(aged.confidence, .heuristic)
        let ancient = SessionProjector.project(
            record, now: base.addingTimeInterval(2 * policy.activityConfidenceDecay + 1))
        XCTAssertEqual(ancient.confidence, .unknown)
        // Fully expired evidence must not keep a concrete activity: a stale
        // terminal error otherwise paints as a live fault forever.
        XCTAssertEqual(ancient.activity, .unknown)
        XCTAssertEqual(ancient.lifecycle, .stale)
        XCTAssertEqual(ancient.fusionDecision.reason, .expired)
    }

    /// Shadow/legacy path must mirror the fusion expiry rule so the menu bar
    /// never shows a confident-looking error while confidence is unknown.
    func testLegacyExpiredTerminalErrorProjectsUnknownAndStale() {
        let r = record(status: hookStatus(.error, at: base, terminal: true))
        let policy = ProjectionPolicy()
        let ancient = SessionProjector.projectLegacy(
            r, now: base.addingTimeInterval(2 * policy.activityConfidenceDecay + 1))
        XCTAssertEqual(ancient.activity, .unknown)
        XCTAssertEqual(ancient.confidence, .unknown)
        XCTAssertEqual(ancient.lifecycle, .stale)
        XCTAssertEqual(ancient.fusionDecision.reason, .expired)
    }

    // MARK: Attention independent

    func testAttentionComesOnlyFromAttentionEvidence() {
        let unseen = AttentionEvidence(state: .unseen, source: .hook, observedAt: base)
        let effective = SessionProjector.project(
            record(status: hookStatus(.turnFinished, at: base, terminal: true), attention: unseen),
            now: base)
        XCTAssertEqual(effective.attention, .unseen)
    }

    // MARK: activityChangedAt

    func testActivityChangedAtComesFromActivitySince() {
        var status = hookStatus(.working, at: base.addingTimeInterval(100))
        status.activitySince = base.addingTimeInterval(40)
        let effective = SessionProjector.project(record(status: status), now: base.addingTimeInterval(101))
        XCTAssertEqual(effective.activityChangedAt, base.addingTimeInterval(40))
    }

    // MARK: Determinism

    func testSameEvidenceSameTimeIsBitwiseIdentical() {
        let r = record(
            status: hookStatus(.working, at: base),
            attention: AttentionEvidence(state: .unseen, source: .hook, observedAt: base))
        let now = base.addingTimeInterval(3)
        XCTAssertEqual(SessionProjector.project(r, now: now), SessionProjector.project(r, now: now))
    }

    // MARK: Diagnostics

    func testDiagnosticsCountsSuppressionsDecayAndExpiredBindings() {
        let policy = ProjectionPolicy()
        let expired = WindowBindingEvidence(
            resolution: .unbound, source: .ax,
            evaluatedAt: base, expiresAt: base.addingTimeInterval(30))
        let suppressed = HistoryEntry(at: base, kind: HistoryKinds.suppressedProviderOverride, source: .ax)
        let r = record(
            status: hookStatus(.working, at: base), binding: expired,
            history: [suppressed, suppressed])
        let d = SessionProjector.diagnostics(
            r, now: base.addingTimeInterval(policy.activityConfidenceDecay + 60))
        XCTAssertEqual(d.suppressedOverrides, 2)
        XCTAssertEqual(d.decayedStatuses, 1)
        XCTAssertEqual(d.expiredBindings, 1)
    }
}
