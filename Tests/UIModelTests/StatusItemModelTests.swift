import XCTest
import DomainCore
@testable import UIModel

final class StatusItemModelTests: XCTestCase {
    /// Fixed "now" so finished-hide clocks do not hide fixtures built at `now`.
    private let now = Date(timeIntervalSince1970: 2_000_000)

    private func session(
        _ id: String, _ activity: ActivityState,
        attention: AttentionState = .seen,
        confidence: Confidence = .exact,
        lifecycle: Lifecycle = .live,
        age: TimeInterval = 0,
        lastObservedAge: TimeInterval? = nil,
        fusionReason: FusionReason? = nil,
        hasProcessIdentity: Bool = false,
        firstPromptAt: Date? = Date(timeIntervalSince1970: 1_999_000),
        backgroundAge: TimeInterval? = nil,
        unverifiedAge: TimeInterval? = nil
    ) -> EffectiveSession {
        let changed = now.addingTimeInterval(-age)
        let observed = now.addingTimeInterval(-(lastObservedAge ?? age))
        let conf: Confidence
        if fusionReason == .expired {
            conf = .unknown
        } else {
            conf = confidence
        }
        let act: ActivityState = fusionReason == .expired ? .unknown : activity
        let fusion = FusionDecision(
            activity: act,
            lifecycle: lifecycle,
            confidence: conf,
            score: conf == .exact ? 1 : (conf == .heuristic ? 0.65 : 0),
            supportingSensors: [],
            conflicts: [],
            reason: fusionReason
                ?? (conf == .exact
                    ? .authoritative
                    : (conf == .heuristic ? .heuristic : .noEvidence)),
            observedAt: observed,
            activitySince: changed,
            age: age)
        return EffectiveSession(
            key: SessionKey(provider: "claude-code", providerSessionID: id),
            cwd: "/tmp/\(id)", tty: nil, parentPID: nil, processTree: [],
            activity: act, attention: attention, confidence: conf, lifecycle: lifecycle,
            activityChangedAt: changed,
            lastObservedAt: observed,
            closedAt: lifecycle == .closed ? observed : nil,
            firstPromptAt: firstPromptAt,
            fusionDecision: fusion,
            hasProcessIdentity: hasProcessIdentity,
            backgroundActivityAt: backgroundAge.map { now.addingTimeInterval(-$0) },
            backgroundCompletionUnverifiedAt: unverifiedAge.map { now.addingTimeInterval(-$0) })
    }

    /// The menu-bar summary must not read as confident whole-session
    /// completion when background completion is unverified. Badges and roles
    /// stay those of the primary state.
    func testUnverifiedBackgroundCompletionQualifiesTheSpokenSummary() {
        let policy = ProjectionPolicy()
        let quiet = policy.backgroundActiveWindow + 30
        let model = StatusItemProjection.make(
            [session("bg", .turnFinished, backgroundAge: quiet, unverifiedAge: quiet)],
            now: now, policy: policy)
        XCTAssertEqual(roles(model), [.finished])
        XCTAssertEqual(model.accessibleLabel, "1 fertig, 1 Hintergrundstatus unklar")
    }

    func testBlockerWithUnverifiedBackgroundKeepsItsRole() {
        let model = StatusItemProjection.make(
            [session("p", .needsInput(.permission), unverifiedAge: 200)], now: now)
        XCTAssertEqual(roles(model).first, .needsInput)
        XCTAssertTrue(
            model.accessibleLabel.hasSuffix(", 1 Hintergrundstatus unklar"),
            model.accessibleLabel)
    }

    func testStaleSessionWithTheFactIsNotQualified() {
        let model = StatusItemProjection.make(
            [session("bg", .turnFinished, lifecycle: .stale, unverifiedAge: 200)], now: now)
        XCTAssertEqual(roles(model), [.uncertain])
        XCTAssertFalse(model.accessibleLabel.contains("Hintergrundstatus unklar"))
    }

    func testFreshBackgroundWindowIsNotQualified() {
        let model = StatusItemProjection.make(
            [session("bg", .turnFinished, backgroundAge: 10, unverifiedAge: 10)], now: now)
        XCTAssertEqual(roles(model), [.backgroundActive])
        XCTAssertEqual(model.accessibleLabel, "1 Hintergrundarbeit")
    }

    private func roles(_ model: StatusItemModel) -> [SignalRole] { model.badges.map(\.role) }

    /// Background work is a signal of its own in the menu bar: counted, blue,
    /// and ranked right after working (issue B1, 2026-08-15 register).
    func testBackgroundActiveIsCountedWithItsOwnRoleAfterWorking() {
        let model = StatusItemProjection.make(
            [
                session("bg", .turnFinished, backgroundAge: 10),
                session("work", .working),
            ], now: now)
        XCTAssertEqual(roles(model), [.working, .backgroundActive])
        XCTAssertEqual(model.accessibleLabel, "1 arbeiten, 1 Hintergrundarbeit")
    }

    /// The badge must match what the panel row says, guard order included:
    /// stale background rows are "unklar", aged-out ones are "fertig".
    func testBackgroundRoleMirrorsThePanelGuardOrder() {
        let stale = StatusItemProjection.make(
            [session("bg", .turnFinished, lifecycle: .stale, backgroundAge: 10)], now: now)
        XCTAssertEqual(roles(stale), [.uncertain])

        let policy = ProjectionPolicy()
        let decayed = StatusItemProjection.make(
            [
                session(
                    "bg", .turnFinished,
                    backgroundAge: policy.backgroundActiveWindow + 1)
            ],
            now: now, policy: policy)
        XCTAssertEqual(roles(decayed), [.finished])
    }

    func testUnknownConfidenceNeverCountsAsConfidentWorking() {
        let model = StatusItemProjection.make(
            [session("old", .working, confidence: .unknown)], now: now)
        XCTAssertEqual(roles(model), [.uncertain])
        XCTAssertFalse(roles(model).contains(.working))
        XCTAssertEqual(model.accessibleLabel, "1 Status unklar")
    }

    /// Most urgent first, so a crowded menu bar drops the least important.
    func testBadgesAreOrderedBySeverity() {
        let model = StatusItemProjection.make(
            [
                session("a", .working),
                session("b", .working),
                session("c", .needsInput(.permission), attention: .unseen),
                session("d", .turnFinished, attention: .unseen),
                session("e", .error, attention: .unseen),
            ], now: now, maxBadges: 4)
        XCTAssertEqual(roles(model), [.needsInput, .error, .working, .finished])
        XCTAssertEqual(model.badges.map(\.count), [1, 1, 2, 1])
        XCTAssertEqual(
            model.accessibleLabel,
            "1 braucht Eingabe, 1 Fehler, 2 arbeiten, 1 fertig")
        XCTAssertFalse(model.showsPlaceholderGlyph)
    }

    func testExtraCategoriesCollapseIntoOneOverflowBadge() {
        let model = StatusItemProjection.make(
            [
                session("a", .needsInput(.permission), attention: .unseen),
                session("b", .error, attention: .unseen),
                session("c", .turnFinished, attention: .unseen),
                session("d", .working),
                session("e", .working),
            ], now: now, maxBadges: 2)
        XCTAssertEqual(model.badges.count, 3)
        XCTAssertTrue(try XCTUnwrap(model.badges.last).isOverflow)
        XCTAssertEqual(model.badges.last?.count, 3, "the collapsed categories keep their counts")
        XCTAssertTrue(
            model.accessibleLabel.contains("2 arbeiten"),
            "the spoken summary still names everything")
    }

    /// Badge and panel both present a fresh finished session; closed stays
    /// hidden. A still-visible stale row is counted as uncertain (panel
    /// signalState), not dropped from the badge alone.
    func testStaleVisibleCountedAsUncertainClosedHiddenFinishedReady() {
        let model = StatusItemProjection.make(
            [
                session(
                    "a", .working, lifecycle: .stale, age: 10 * 60,
                    fusionReason: .expired, hasProcessIdentity: true),
                session("b", .turnFinished, attention: .seen),
                session("c", .idle, firstPromptAt: nil),
                session("d", .turnFinished, attention: .unseen, lifecycle: .closed),
            ], now: now)
        XCTAssertEqual(Set(roles(model)), Set([.finished, .uncertain]))
        XCTAssertEqual(model.badges.first(where: { $0.role == .finished })?.count, 1)
        XCTAssertEqual(model.badges.first(where: { $0.role == .uncertain })?.count, 1)
        XCTAssertFalse(model.showsPlaceholderGlyph)
    }

    func testEmptyState() {
        let model = StatusItemProjection.make([], now: now)
        XCTAssertTrue(model.badges.isEmpty)
        XCTAssertTrue(model.showsPlaceholderGlyph)
        XCTAssertEqual(model.accessibleLabel, "Keine aktiven Sessions")
    }

    // MARK: STATE-001 in the menu bar

    /// A category whose every session rests on aged evidence is drawn dimmer,
    /// and the spoken label says so.
    func testCategoryOnAgedEvidenceIsDimmedAndAnnounced() throws {
        let model = StatusItemProjection.make(
            [session("a", .working, confidence: .heuristic)], now: now)
        XCTAssertTrue(try XCTUnwrap(model.badges.first).dimmed)
        XCTAssertEqual(model.accessibleLabel, "1 arbeiten, Status unklar")
    }

    func testOneConfidentSessionKeepsTheCategoryUndimmed() throws {
        let model = StatusItemProjection.make(
            [
                session("a", .working, confidence: .heuristic),
                session("b", .working, confidence: .exact),
            ], now: now)
        XCTAssertFalse(try XCTUnwrap(model.badges.first).dimmed)
        XCTAssertEqual(model.accessibleLabel, "2 arbeiten")
    }

    // MARK: Animation

    func testAnimatedStatesCarryAPulsePeriod() throws {
        let model = StatusItemProjection.make(
            [
                session("a", .working),
                session("b", .needsInput(.permission), attention: .unseen),
            ], now: now, maxBadges: 4)
        for badge in model.badges {
            XCTAssertNotNil(badge.pulsePeriod, badge.role.rawValue)
        }
    }

    func testReduceMotionRemovesEveryPulse() {
        let model = StatusItemProjection.make(
            [
                session("a", .working),
                session("b", .needsInput(.permission), attention: .unseen),
            ], now: now, reduceMotion: true, maxBadges: 4)
        XCTAssertTrue(model.badges.allSatisfy { $0.pulsePeriod == nil })
    }

    // MARK: The emoji encoding is gone

    /// The menu bar used to be a string of emoji: a fourth colour encoding that
    /// no test could reach and that could not express aged evidence.
    func testNoProducedStringContainsEmoji() {
        let model = StatusItemProjection.make(
            [
                session("a", .working),
                session("b", .needsInput(.permission), attention: .unseen),
                session("c", .error, attention: .unseen),
                session("d", .turnFinished, attention: .unseen),
            ], now: now, maxBadges: 4)
        var strings = [model.accessibleLabel]
        strings += SignalRole.allCases.map { StatusItemProjection.word(for: $0) }
        for string in strings {
            for scalar in string.unicodeScalars {
                XCTAssertFalse(
                    scalar.properties.isEmojiPresentation,
                    "emoji \(scalar) in \"\(string)\"")
            }
        }
    }

    // MARK: Badge / panel consistency

    /// One mixed fixture: badge counts equal PanelViewModel.rows per role.
    func testBadgeCountsMatchPanelRowsOnMixedFixture() {
        let sessions = [
            session("fresh-fin", .turnFinished, age: 60),  // finished
            session("rest-fin", .turnFinished, age: 12 * 60),  // finished resting
            session("inactive-fin", .turnFinished, age: 25 * 60),  // inactive
            session("hide-fin", .turnFinished, age: 61 * 60),  // hidden
            session("work", .working, age: 30),  // working
            session("need", .needsInput(.permission), attention: .unseen, age: 30),
            session(
                "stale-vis", .working, lifecycle: .stale, age: 10 * 60,
                fusionReason: .expired, hasProcessIdentity: true),  // uncertain
            session(
                "stale-hid", .working, lifecycle: .stale, age: 31 * 60,
                fusionReason: .expired, hasProcessIdentity: true),  // hidden both
        ]

        let badges = StatusItemProjection.make(sessions, now: now, maxBadges: 5)
        let rows = PanelViewModel.rows(sessions, now: now)

        func badgeCount(_ role: SignalRole) -> Int {
            badges.badges.filter { !$0.isOverflow && $0.role == role }
                .reduce(0) { $0 + $1.count }
        }
        func rowCount(_ state: SessionSignalState) -> Int {
            rows.filter { $0.signalState == state }.count
        }

        XCTAssertEqual(badgeCount(.finished), rowCount(.finished))
        XCTAssertEqual(badgeCount(.working), rowCount(.working))
        XCTAssertEqual(badgeCount(.needsInput), rowCount(.needsInput))
        XCTAssertEqual(badgeCount(.error), rowCount(.error))
        XCTAssertEqual(badgeCount(.uncertain), rowCount(.uncertain))

        // Stale-hidden and finished-retired sessions appear in neither surface.
        XCTAssertFalse(rows.contains { $0.id.contains("stale-hid") })
        XCTAssertFalse(rows.contains { $0.id.contains("hide-fin") })
        XCTAssertEqual(rowCount(.finished), 2)  // fresh + resting
        XCTAssertEqual(rowCount(.working), 1)
        XCTAssertEqual(rowCount(.needsInput), 1)
        XCTAssertEqual(rowCount(.uncertain), 1)
        XCTAssertTrue(rows.contains { $0.id.contains("rest-fin") && $0.isResting })
        XCTAssertTrue(rows.contains { $0.id.contains("fresh-fin") && !$0.isResting })

        // An aged finish keeps a counted role of its own, so badge and panel
        // agree on it exactly as they do on every other signal state.
        XCTAssertEqual(rowCount(.inactive), 1)  // 25 min; 61 min is retired
        XCTAssertEqual(badgeCount(.inactive), rowCount(.inactive))
        XCTAssertTrue(rows.contains { $0.id.contains("inactive-fin") })
        XCTAssertEqual(
            rows.first { $0.id.contains("inactive-fin") }?.activityLabel, "inaktiv")
    }

    /// Consistency must survive a non-default policy. The badge took a policy
    /// while the panel hardcoded the defaults, so shortened windows moved one
    /// surface and not the other; both now read the same object.
    func testBadgeAndPanelAgreeUnderANonDefaultPolicy() {
        var policy = ProjectionPolicy()
        policy.finishedRestAfter = 30
        policy.finishedInactiveAfter = 120
        policy.finishedHideAfter = 600
        let sessions = [
            session("fresh", .turnFinished, age: 10),
            session("resting", .turnFinished, age: 60),
            session("inactive", .turnFinished, age: 300),
        ]

        let badges = StatusItemProjection.make(
            sessions, now: now, maxBadges: 5, policy: policy)
        let rows = PanelViewModel.rows(sessions, now: now, policy: policy)

        let badged = badges.badges.filter { !$0.isOverflow && $0.role == .finished }
            .reduce(0) { $0 + $1.count }
        XCTAssertEqual(badged, rows.filter { $0.signalState == .finished }.count)
        XCTAssertEqual(rows.count, 3, "every row is below the custom retirement window")
        XCTAssertTrue(rows.contains { $0.id.contains("resting") && $0.isResting })
        XCTAssertTrue(
            rows.contains { $0.id.contains("inactive") && $0.signalState == .inactive },
            "the 300 s row is past the shortened relabel window")
        XCTAssertEqual(badged, 2, "the aged row moves to the inactive role, not out of the badge")
    }

    /// The menu bar must never report less than the panel is showing. Omitting
    /// inactive from the counter made `accessibleLabel` say "Keine aktiven
    /// Sessions" while the rail was showing violet rows, which is the exact
    /// badge/panel contradiction the project forbids.
    func testInactiveOnlyFixtureIsCountedAndSpokenNotReportedAsEmpty() {
        let sessions = [
            session("a", .turnFinished, age: 20 * 60),
            session("b", .turnFinished, age: 30 * 60),
            session("c", .turnFinished, age: 40 * 60),
        ]
        let model = StatusItemProjection.make(sessions, now: now)
        let rows = PanelViewModel.rows(sessions, now: now)

        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.map(\.signalState), [.inactive, .inactive, .inactive])
        XCTAssertEqual(
            model.badges.filter { !$0.isOverflow && $0.role == .inactive }
                .reduce(0) { $0 + $1.count },
            3)
        XCTAssertEqual(model.accessibleLabel, "3 inaktiv")
        XCTAssertFalse(model.showsPlaceholderGlyph)
    }

    /// Prompted idle is recovered/test-only; it presents as finished on the
    /// rail and in the menu bar. Never-used idle stays hidden (SignalVisibility).
    func testPromptedIdleIsPresentedAsFinishedAndBadged() {
        let sessions = [session("idle", .idle, age: 30)]
        let rows = PanelViewModel.rows(sessions, now: now)
        XCTAssertEqual(rows.map(\.signalState), [.finished])
        let badges = StatusItemProjection.make(sessions, now: now).badges
            .filter { !$0.isOverflow }
        XCTAssertEqual(badges.map(\.role), [.finished])
        XCTAssertEqual(badges.map(\.count), [1])
    }
}

/// Menu-bar animation is a per-badge property, so the renderer can pre-compute
/// a whole breath instead of animating a layer.
final class StatusBadgeAnimationContractTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000)

    private func session(
        _ activity: ActivityState, attention: AttentionState = .seen,
        confidence: Confidence = .exact
    ) -> EffectiveSession {
        EffectiveSession(
            key: SessionKey(provider: "claude-code", providerSessionID: UUID().uuidString),
            cwd: "/tmp/p", tty: nil, parentPID: nil, processTree: [],
            activity: activity, attention: attention, confidence: confidence,
            lifecycle: .live, activityChangedAt: now,
            lastObservedAt: now, closedAt: nil,
            firstPromptAt: now.addingTimeInterval(-10))
    }

    /// Each animated role keeps its own rhythm, which is what distinguishes the
    /// states once every symbol is a circle.
    func testAnimatedRolesHaveDistinctPeriods() {
        let periods = [SessionSignalState.working, .needsInput, .error]
            .compactMap { BeaconStyleFactory.style(for: $0).pulse?.period }
        XCTAssertEqual(periods.count, 3)
        XCTAssertEqual(Set(periods).count, 3, "no two animated states may share a rhythm")
    }

    func testStaticRolesReportNoPeriodSoTheRendererCanSkipTheTimer() {
        for state in [SessionSignalState.finished, .idle, .uncertain] {
            XCTAssertNil(BeaconStyleFactory.style(for: state).pulse, state.rawValue)
        }
        let model = StatusItemProjection.make(
            [session(.working, confidence: .unknown)], now: now)
        XCTAssertNil(
            model.badges.first?.pulsePeriod,
            "an uncertain badge must not drive an animation")
    }

    func testLiveUnknownActivityCountsAsUncertainLikeThePanel() {
        let unknown = session(.unknown, confidence: .exact)
        XCTAssertEqual(PanelViewModel.signalState(for: unknown, now: now), .uncertain)
        let model = StatusItemProjection.make([unknown], now: now)
        XCTAssertEqual(model.badges.map(\.role), [.uncertain])
        XCTAssertFalse(model.accessibleLabel.contains("Keine aktiven Sessions"))
    }

    func testOverflowBadgeNeverAnimates() {
        let model = StatusItemProjection.make(
            [
                session(.needsInput(.permission), attention: .unseen),
                session(.error, attention: .unseen),
                session(.turnFinished, attention: .unseen),
                session(.working),
            ], now: now, maxBadges: 1)
        XCTAssertTrue(try! XCTUnwrap(model.badges.last).isOverflow)
        XCTAssertNil(model.badges.last?.pulsePeriod)
    }
}
