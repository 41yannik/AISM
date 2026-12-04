import XCTest
import DomainCore
@testable import UIModel

final class PanelViewModelTests: XCTestCase {
    /// Defaults to a session that has already carried a turn, so these tests
    /// exercise layout and colour rather than the never-used filter. The
    /// filter itself is covered by `SignalVisibilityTests`.
    private func session(
        _ id: String, _ activity: ActivityState,
        provider: String = "claude-code",
        attention: AttentionState = .seen,
        confidence: Confidence = .exact,
        lifecycle: Lifecycle = .live,
        changedAt: TimeInterval = 1000,
        firstPromptAt: Date? = Date(timeIntervalSince1970: 900),
        backgroundAt: TimeInterval? = nil,
        unverifiedAt: TimeInterval? = nil
    ) -> EffectiveSession {
        EffectiveSession(
            key: SessionKey(provider: provider, providerSessionID: id),
            cwd: "/Users/dev/\(id)-project", tty: nil, parentPID: nil, processTree: [],
            activity: activity, attention: attention, confidence: confidence, lifecycle: lifecycle,
            activityChangedAt: Date(timeIntervalSince1970: changedAt),
            lastObservedAt: Date(timeIntervalSince1970: changedAt),
            closedAt: lifecycle == .closed ? Date(timeIntervalSince1970: changedAt) : nil,
            firstPromptAt: firstPromptAt,
            backgroundActivityAt: backgroundAt.map(Date.init(timeIntervalSince1970:)),
            backgroundCompletionUnverifiedAt: unverifiedAt.map(Date.init(timeIntervalSince1970:)))
    }

    func testRowsHideClosedAndFollowTheRailOrder() {
        let sessions = [
            session("a", .idle),
            session("b", .needsInput(.question), attention: .unseen),
            session("c", .turnFinished, attention: .unseen, lifecycle: .closed),
        ]
        let rows = PanelViewModel.rows(sessions, now: Date(timeIntervalSince1970: 1060))
        // closed 'c' hidden. The rail follows PanelOrdering, not the DomainCore
        // urgency order: prompted idle shows as finished and sorts first.
        XCTAssertEqual(rows.map(\.id), ["claude-code#a", "claude-code#b"])
    }

    func testRowContent() {
        let sessions = [session("x", .working, changedAt: 1000)]
        let rows = PanelViewModel.rows(sessions, now: Date(timeIntervalSince1970: 1000 + 125))
        let row = rows[0]
        XCTAssertEqual(row.signalState, .working)
        XCTAssertEqual(row.name, "x-project")
        XCTAssertEqual(row.activityLabel, "arbeitet")
        XCTAssertEqual(row.durationText, "2m")
        XCTAssertEqual(row.confidenceText, "exakt")
        XCTAssertFalse(row.canAcknowledge)
        XCTAssertEqual(row.providerName, "Claude Code")
        XCTAssertEqual(row.accessibilityLabel, "x-project, Claude Code, arbeitet, seit 2m, exakt")
    }

    func testUnseenSessionOffersSeparateAcknowledgeAction() {
        let row = PanelViewModel.rows(
            [session("pending", .turnFinished, attention: .unseen)],
            now: Date(timeIntervalSince1970: 1_000))[0]
        XCTAssertTrue(row.canAcknowledge)
    }

    func testStaleRowUsesUncertainSymbolAndConfidence() {
        let sessions = [session("y", .working, confidence: .exact, lifecycle: .stale, changedAt: 1000)]
        let row = PanelViewModel.rows(sessions, now: Date(timeIntervalSince1970: 1000))[0]
        XCTAssertEqual(row.signalState, .uncertain)
        XCTAssertEqual(row.activityLabel, "unklar (zuletzt: arbeitet)")
        XCTAssertEqual(row.confidenceText, "veraltet")
    }

    func testHeuristicRowKeepsItsColourAndSaysGeschaetzt() {
        let row = PanelViewModel.rows(
            [session("h", .working, confidence: .heuristic)],
            now: Date(timeIntervalSince1970: 1_000))[0]
        XCTAssertEqual(row.signalState, .working)
        XCTAssertEqual(row.activityLabel, "arbeitet · geschätzt")
    }

    func testUnknownActivityLabelIsUnklar() {
        let row = PanelViewModel.rows(
            [session("u", .unknown)],
            now: Date(timeIntervalSince1970: 1_000))[0]
        XCTAssertEqual(row.activityLabel, "unklar")
        XCTAssertEqual(row.signalState, .uncertain)
    }

    func testUnknownConfidenceTextIsUnklar() {
        let row = PanelViewModel.rows(
            [session("u", .idle, confidence: .unknown)],
            now: Date(timeIntervalSince1970: 1_000))[0]
        XCTAssertEqual(row.confidenceText, "unklar")
        XCTAssertEqual(row.signalState, .uncertain)
    }

    func testMissingWindowLabelIsKeinFenster() {
        let row = PanelViewModel.rows(
            [session("x", .working)],
            now: Date(timeIntervalSince1970: 1_000))[0]
        XCTAssertEqual(row.windowLabel, "kein Fenster")
        // Hover omits the Fenster line when there is no real host.
        XCTAssertFalse(row.detail.lines.contains { $0.label == "Fenster" })
    }

    func testKnownWindowLabelIsPassedThrough() {
        let sessions = [session("x", .working)]
        let row = PanelViewModel.rows(
            sessions,
            now: Date(timeIntervalSince1970: 1_000),
            windowLabels: ["claude-code#x": "VS Code"])[0]
        XCTAssertEqual(row.windowLabel, "VS Code")
        let values = Dictionary(uniqueKeysWithValues: row.detail.lines.map { ($0.label, $0.value) })
        XCTAssertEqual(values["Fenster"], "VS Code")
    }

    func testDashWindowLabelMapsToKeinFenster() {
        let sessions = [session("x", .working)]
        let row = PanelViewModel.rows(
            sessions,
            now: Date(timeIntervalSince1970: 1_000),
            windowLabels: ["claude-code#x": "—"])[0]
        XCTAssertEqual(row.windowLabel, "kein Fenster")
    }

    func testMissingCWDUsesSessionIDAsNonemptyAccessibleName() {
        var missingCWD = session("session-123", .idle)
        missingCWD.cwd = ""
        let row = PanelViewModel.rows(
            [missingCWD],
            now: Date(timeIntervalSince1970: 1_000)
        )[0]
        XCTAssertEqual(row.name, "session-123")
        XCTAssertTrue(row.accessibilityLabel.hasPrefix("session-123,"))
    }

    func testCodexWithoutHeaderDerivedProjectCannotNavigateBySharedAncestry() {
        var unclassified = session("session-123", .working, provider: "codex")
        unclassified.cwd = ""
        unclassified.workspaceRoot = nil

        let row = PanelViewModel.rows(
            [unclassified],
            now: Date(timeIntervalSince1970: 1_000),
            windowLabels: [unclassified.key.storageKey: "VS Code"]
        )[0]

        XCTAssertFalse(row.canNavigate)
        XCTAssertEqual(row.blockedNavigationLabel, "Projektpfad fehlt, Sprung nicht möglich")
        XCTAssertEqual(row.windowLabel, "VS Code", "host label remains informational")
    }

    func testDuplicateProjectNamesAreDeterministicallyDistinguished() {
        var first = session("session-a", .working)
        first.cwd = "/repo/project"
        first.workspaceRoot = "/repo/project"
        var second = session("session-b", .working)
        second.cwd = "/repo/project/Sources"
        second.workspaceRoot = "/repo/project"

        let rows = PanelViewModel.rows([first, second], now: Date(timeIntervalSince1970: 1_000))

        // The ordinal is part of the visible name, not a grey side note.
        XCTAssertEqual(Set(rows.map(\.name)).count, 2)
        XCTAssertTrue(rows.allSatisfy { $0.name.hasPrefix("project · ") })
    }

    func testSameProjectAcrossProvidersKeepsProjectNameAndShowsProvider() {
        var claude = session("claude-session", .working)
        claude.cwd = "/repo/shared"
        claude.workspaceRoot = "/repo/shared"
        var codex = session("codex-session", .turnFinished, provider: "codex", attention: .unseen)
        codex.cwd = "/repo/shared"
        codex.workspaceRoot = "/repo/shared"

        let rows = PanelViewModel.rows([claude, codex], now: Date(timeIntervalSince1970: 1_000))

        // Different providers are already distinguishable, so no ordinal.
        XCTAssertEqual(Set(rows.map(\.name)), ["shared"])
        XCTAssertEqual(Set(rows.map(\.providerName)), ["Claude Code", "Codex"])
        XCTAssertEqual(Set(rows.map(\.signalState)), [.working, .finished])
    }

    func testAllProvidersRemainDistinctInOneWorkspace() {
        let providers = AIProviderCatalog.all.map(\.id)
        let sessions = providers.enumerated().map { index, provider -> EffectiveSession in
            var value = session("session-\(index)", .working, provider: provider)
            value.cwd = "/repo/shared/Sources"
            value.workspaceRoot = "/repo/shared"
            return value
        }

        let rows = PanelViewModel.rows(sessions, now: Date(timeIntervalSince1970: 1_000))

        XCTAssertEqual(rows.count, AIProviderCatalog.all.count)
        XCTAssertEqual(Set(rows.map(\.id)).count, AIProviderCatalog.all.count)
        XCTAssertEqual(Set(rows.map(\.providerName)), Set(AIProviderCatalog.all.map(\.displayName)))
        XCTAssertTrue(rows.allSatisfy { $0.name == "shared" && $0.signalState == .working })
    }

    func testEveryActivityMapsToAColorIndependentSignalState() {
        XCTAssertEqual(
            PanelViewModel.rows([session("working", .working)], now: Date(timeIntervalSince1970: 1_000))[0].signalState, .working)
        XCTAssertEqual(
            PanelViewModel.rows([session("input", .needsInput(.question))], now: Date(timeIntervalSince1970: 1_000))[0].signalState,
            .needsInput)
        XCTAssertEqual(
            PanelViewModel.rows([session("done", .turnFinished, attention: .unseen)], now: Date(timeIntervalSince1970: 1_000))[0]
                .signalState, .finished)
        XCTAssertEqual(
            PanelViewModel.rows([session("seen-done", .turnFinished, attention: .seen)], now: Date(timeIntervalSince1970: 1_000))[0]
                .signalState, .finished)
        XCTAssertEqual(PanelViewModel.rows([session("idle", .idle)], now: Date(timeIntervalSince1970: 1_000))[0].signalState, .finished)
        XCTAssertEqual(PanelViewModel.rows([session("error", .error)], now: Date(timeIntervalSince1970: 1_000))[0].signalState, .error)
        XCTAssertEqual(
            PanelViewModel.rows([session("unknown", .unknown)], now: Date(timeIntervalSince1970: 1_000))[0].signalState, .uncertain)
        let aged = Date(timeIntervalSince1970: 1_000 + 20 * 60)
        XCTAssertEqual(
            PanelViewModel.rows([session("cold", .turnFinished)], now: aged)[0].signalState,
            .inactive)
    }

    // MARK: inactive relabel

    /// The whole point of the state is the moment it appears, so the boundary
    /// is pinned on both sides through the real row pipeline.
    func testFinishedRowBecomesInactiveExactlyAtTheThreshold() {
        let policy = ProjectionPolicy()
        func row(afterSeconds age: TimeInterval) -> SessionRowModel {
            PanelViewModel.rows(
                [session("done", .turnFinished, changedAt: 1_000)],
                now: Date(timeIntervalSince1970: 1_000 + age), policy: policy)[0]
        }

        let fresh = row(afterSeconds: policy.finishedInactiveAfter - 1)
        XCTAssertEqual(fresh.signalState, .finished)
        XCTAssertEqual(fresh.activityLabel, "fertig")

        for age in [policy.finishedInactiveAfter, policy.finishedInactiveAfter + 1] {
            let cold = row(afterSeconds: age)
            XCTAssertEqual(cold.signalState, .inactive, "age \(age)")
            XCTAssertEqual(cold.activityLabel, "inaktiv", "age \(age)")
            XCTAssertEqual(cold.durationText, "15m", "age \(age)")
            XCTAssertTrue(
                cold.accessibilityLabel.contains(", inaktiv, seit 15m"),
                "VoiceOver must read the same words as the row: \(cold.accessibilityLabel)")
        }
    }

    /// The hover card reads its status from the same row, so the relabel needs
    /// no second edit there; the line names it matches on stay untouched.
    func testHoverDetailShowsTheInactiveStatusAndItsDuration() throws {
        let now = Date(timeIntervalSince1970: 1_000 + 25 * 60)
        let row = PanelViewModel.rows([session("done", .turnFinished, changedAt: 1_000)], now: now)[0]
        let status = try XCTUnwrap(row.detail.lines.first { $0.label == "Status" })
        XCTAssertEqual(status.value, "inaktiv")
        let since = try XCTUnwrap(row.detail.lines.first { $0.label == "Status seit" })
        XCTAssertEqual(since.value, "25m")
    }

    /// The guard order is the ONLY thing keeping an unvouched row out of the
    /// inactive state: `isInactive` never looks at confidence, so a live, seen,
    /// aged finish with `confidence == .unknown` satisfies it completely. Swap
    /// the two checks and this session would claim a confident "inaktiv" on
    /// evidence nobody can vouch for, which is the one thing the product must
    /// never do. The stale case below cannot catch that, because a stale
    /// session fails `isInactive`'s `.live` requirement anyway.
    func testAgedFinishWithUnknownConfidenceStaysUncertainInBothSurfaces() {
        let now = Date(timeIntervalSince1970: 1_000 + 20 * 60)
        let unvouched = session("unvouched", .turnFinished, confidence: .unknown)
        XCTAssertTrue(
            SessionSort.isInactive(unvouched, now: now),
            "precondition: only the guard order, not the predicate, rejects this")

        let row = PanelViewModel.rows([unvouched], now: now)[0]
        XCTAssertEqual(row.signalState, .uncertain)
        XCTAssertEqual(
            row.activityLabel, "unklar (zuletzt: fertig)",
            "the age label must not claim certainty")

        // The badge derives through its own switch and must agree.
        let badges = StatusItemProjection.make([unvouched], now: now, maxBadges: 5)
        XCTAssertEqual(badges.badges.filter { !$0.isOverflow }.map(\.role), [.uncertain])
    }

    // MARK: background relabel

    /// A finished turn with sub-agents still appending must not present as a
    /// plain, completed "fertig" (issue B1, 2026-08-15 register).
    func testFinishedRowWithFreshBackgroundAppendShowsHintergrundarbeit() {
        let now = Date(timeIntervalSince1970: 1_100)
        let row = PanelViewModel.rows(
            [session("bg", .turnFinished, backgroundAt: 1_090)], now: now)[0]
        XCTAssertEqual(row.signalState, .backgroundActive)
        XCTAssertEqual(row.activityLabel, "Hintergrundarbeit")
        XCTAssertTrue(row.signalState.animates)
    }

    /// The row's clock must not claim the main turn's age as background
    /// duration: the anchor is the newest append, which under-claims at most.
    func testBackgroundDurationAnchorsAtTheNewestAppendNotTheFinish() {
        let now = Date(timeIntervalSince1970: 1_000 + 2 * 3_600)
        let row = PanelViewModel.rows(
            [
                session(
                    "bg", .turnFinished, changedAt: 1_000,
                    backgroundAt: now.timeIntervalSince1970 - 65)
            ],
            now: now)[0]
        XCTAssertEqual(row.signalState, .backgroundActive)
        XCTAssertEqual(
            row.durationText, "1m",
            "not \"2h 0m\": the evidence is the append, not the finish")
        XCTAssertTrue(
            row.accessibilityLabel.contains("Hintergrundarbeit, seit 1m"),
            row.accessibilityLabel)
    }

    func testBackgroundRelabelFallsBackToFertigWhenTheAppendsStop() {
        let policy = ProjectionPolicy()
        let stopped = 1_090 + policy.backgroundActiveWindow + 1
        let row = PanelViewModel.rows(
            [session("bg", .turnFinished, backgroundAt: 1_090)],
            now: Date(timeIntervalSince1970: stopped), policy: policy)[0]
        XCTAssertEqual(row.signalState, .finished)
        XCTAssertEqual(row.activityLabel, "fertig")
    }

    /// Deliberately no attention guard: an unseen finish with running
    /// background work is more truthfully "Hintergrundarbeit"; the
    /// unseen badge is carried by attention, not by the label.
    func testUnseenFinishedRowWithBackgroundStillShowsBackground() {
        let row = PanelViewModel.rows(
            [session("bg", .turnFinished, attention: .unseen, backgroundAt: 1_090)],
            now: Date(timeIntervalSince1970: 1_100))[0]
        XCTAssertEqual(row.signalState, .backgroundActive)
        XCTAssertTrue(row.canAcknowledge, "the unseen result is still owed")
    }

    func testStaleRowWithBackgroundStaysUncertain() {
        let row = PanelViewModel.rows(
            [session("bg", .turnFinished, lifecycle: .stale, backgroundAt: 1_090)],
            now: Date(timeIntervalSince1970: 1_100))[0]
        XCTAssertEqual(row.signalState, .uncertain)
    }

    /// Fresh background evidence beats the inactive age statement.
    func testAgedFinishWithFreshBackgroundShowsBackgroundNotInactive() {
        let policy = ProjectionPolicy()
        let now = 1_000 + policy.finishedInactiveAfter + 60
        let row = PanelViewModel.rows(
            [session("bg", .turnFinished, changedAt: 1_000, backgroundAt: now - 10)],
            now: Date(timeIntervalSince1970: now), policy: policy)[0]
        XCTAssertEqual(row.signalState, .backgroundActive)
    }

    /// Attention does not stop the age clock, while unvouched evidence still
    /// outranks the age statement.
    func testUnseenFinishedBecomesInactiveAndStaleStaysUncertain() {
        let now = Date(timeIntervalSince1970: 1_000 + 20 * 60)
        let unseen = PanelViewModel.rows(
            [session("unseen", .turnFinished, attention: .unseen)], now: now)[0]
        XCTAssertEqual(unseen.signalState, .inactive)
        XCTAssertEqual(unseen.activityLabel, "inaktiv")

        let stale = PanelViewModel.rows(
            [session("stale", .turnFinished, lifecycle: .stale)], now: now)[0]
        XCTAssertEqual(stale.signalState, .uncertain)
    }

    // MARK: Unverified background completion (P1)

    private let quietNow = Date(timeIntervalSince1970: 1_090 + ProjectionPolicy().backgroundActiveWindow + 30)

    /// Once the 90 s window expires, a finish behind unverified background
    /// work keeps "fertig" for the main turn and says the rest is unknown.
    func testQuietBackgroundAfterTheWindowQualifiesFertig() {
        let row = PanelViewModel.rows(
            [session("bg", .turnFinished, backgroundAt: 1_090, unverifiedAt: 1_090)],
            now: quietNow)[0]
        XCTAssertEqual(row.signalState, .finished)
        XCTAssertEqual(row.activityLabel, "fertig · Hintergrundstatus unklar")
        XCTAssertTrue(row.backgroundCompletionUnverified)
        XCTAssertTrue(
            row.accessibilityLabel.contains("fertig · Hintergrundstatus unklar"),
            row.accessibilityLabel)
    }

    func testInsideTheWindowTheBackgroundLabelStaysUnqualified() {
        let row = PanelViewModel.rows(
            [session("bg", .turnFinished, backgroundAt: 1_090, unverifiedAt: 1_090)],
            now: Date(timeIntervalSince1970: 1_100))[0]
        XCTAssertEqual(row.signalState, .backgroundActive)
        XCTAssertEqual(row.activityLabel, "Hintergrundarbeit")
        XCTAssertFalse(row.backgroundCompletionUnverified)
    }

    func testPermissionStaysPrimaryAndIsQualified() {
        let row = PanelViewModel.rows(
            [session("bg", .needsInput(.permission), unverifiedAt: 1_090)],
            now: quietNow)[0]
        XCTAssertEqual(row.signalState, .needsInput)
        XCTAssertTrue(
            row.activityLabel.hasSuffix(" · Hintergrundstatus unklar"),
            row.activityLabel)
        XCTAssertFalse(row.activityLabel.hasPrefix("Hintergrundstatus unklar"))
    }

    func testErrorStaysPrimaryAndIsQualified() {
        let row = PanelViewModel.rows(
            [session("bg", .error, unverifiedAt: 1_090)], now: quietNow)[0]
        XCTAssertEqual(row.signalState, .error)
        XCTAssertTrue(
            row.activityLabel.hasSuffix(" · Hintergrundstatus unklar"),
            row.activityLabel)
    }

    func testStaleRootIsUncertainWithoutTheQualifier() {
        let row = PanelViewModel.rows(
            [session("bg", .turnFinished, lifecycle: .stale, unverifiedAt: 1_090)],
            now: quietNow)[0]
        XCTAssertEqual(row.signalState, .uncertain)
        XCTAssertFalse(row.backgroundCompletionUnverified)
        XCTAssertFalse(row.activityLabel.contains("Hintergrundstatus unklar"))
    }

    func testWorkingRowIsNeverQualified() {
        let row = PanelViewModel.rows(
            [session("bg", .working, unverifiedAt: 1_090)], now: quietNow)[0]
        XCTAssertEqual(row.signalState, .working)
        XCTAssertEqual(row.activityLabel, "arbeitet")
    }

    func testInactiveFinishIsQualified() {
        let policy = ProjectionPolicy()
        let now = 1_000 + policy.finishedInactiveAfter + 60
        let row = PanelViewModel.rows(
            [session("bg", .turnFinished, changedAt: 1_000, unverifiedAt: 1_090)],
            now: Date(timeIntervalSince1970: now), policy: policy)[0]
        XCTAssertEqual(row.signalState, .inactive)
        XCTAssertEqual(row.activityLabel, "inaktiv · Hintergrundstatus unklar")
    }

    func testFutureFactDoesNotQualify() {
        let row = PanelViewModel.rows(
            [
                session(
                    "bg", .turnFinished,
                    unverifiedAt: quietNow.timeIntervalSince1970 + 3_600)
            ],
            now: quietNow)[0]
        XCTAssertEqual(row.activityLabel, "fertig")
        XCTAssertFalse(row.backgroundCompletionUnverified)
    }
}

/// Two sessions in the same project must be tellable apart, and a working
/// session must not offer an acknowledgement it would immediately re-raise.
final class PanelRowDisambiguationTests: XCTestCase {

    let base = Date(timeIntervalSince1970: 6_000_000)

    private func session(
        _ id: String, cwd: String, activity: ActivityState = .turnFinished,
        attention: AttentionState = .unseen,
        changedAt offset: TimeInterval = 0
    ) -> EffectiveSession {
        EffectiveSession(
            key: SessionKey(provider: "claude-code", providerSessionID: id),
            cwd: cwd, workspaceRoot: cwd, tty: nil, parentPID: nil, processTree: [],
            activity: activity, attention: attention, confidence: .exact, lifecycle: .live,
            activityChangedAt: base.addingTimeInterval(offset),
            lastObservedAt: base.addingTimeInterval(offset), closedAt: nil)
    }

    /// The provider writes a session name of its own, but its provenance is not
    /// contractual, so the ordinal is derived here instead: deterministic and
    /// provably content-free.
    func testDuplicateProjectNamesGetStableOrdinals() {
        let sessions = [
            session("b", cwd: "/repo/AISM", changedAt: 60),
            session("a", cwd: "/repo/AISM", changedAt: 0),
        ]
        let rows = PanelViewModel.rows(sessions, now: base.addingTimeInterval(120))
        let names = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.name) })
        XCTAssertEqual(names["claude-code#a"], "AISM · 1", "the earlier session is 1")
        XCTAssertEqual(names["claude-code#b"], "AISM · 2")
    }

    func testOrdinalsAreStableAcrossRefreshes() {
        let sessions = [
            session("a", cwd: "/repo/AISM", changedAt: 0),
            session("b", cwd: "/repo/AISM", changedAt: 60),
        ]
        let first = PanelViewModel.rows(sessions, now: base.addingTimeInterval(120))
        let second = PanelViewModel.rows(sessions.reversed(), now: base.addingTimeInterval(300))
        XCTAssertEqual(first.map(\.name), second.map(\.name))
    }

    func testDistinctProjectsGetNoOrdinal() {
        let rows = PanelViewModel.rows(
            [session("a", cwd: "/repo/AISM"), session("b", cwd: "/repo/Other")],
            now: base)
        XCTAssertEqual(Set(rows.map(\.name)), ["AISM", "Other"])
    }

    /// Offering acknowledgement on a working session would let one click clear
    /// a badge the session is about to raise again.
    func testWorkingSessionCannotBeAcknowledged() {
        let rows = PanelViewModel.rows(
            [session("a", cwd: "/repo/AISM", activity: .working, attention: .unseen)], now: base)
        XCTAssertFalse(try! XCTUnwrap(rows.first).canAcknowledge)
    }

    func testFinishedSessionCanBeAcknowledgedWithoutChangingItsVisibleState() {
        let rows = PanelViewModel.rows(
            [session("a", cwd: "/repo/AISM", activity: .turnFinished, attention: .unseen)],
            now: base)
        XCTAssertTrue(try! XCTUnwrap(rows.first).canAcknowledge)
        XCTAssertEqual(rows.first?.signalState, .finished)
    }

    /// A stale row must not look confident, whatever its recorded confidence.
    func testStaleRowIsNeverExactForTheBeacon() {
        var stale = session("a", cwd: "/repo/AISM")
        stale.lifecycle = .stale
        let rows = PanelViewModel.rows([stale], now: base)
        XCTAssertEqual(rows.first?.confidence, .heuristic)
    }
}

/// The hover window's content. It has to stay content-free: it is the one
/// place in the product that shows several facts about a session at once.
final class SessionDetailTests: XCTestCase {

    let base = Date(timeIntervalSince1970: 10_000_000)

    private func session(
        startedAt: Date?, cwd: String = "/repo/AISM",
        workspaceRoot: String = "/repo/AISM",
        lifecycle: Lifecycle = .live,
        confidence: Confidence = .exact
    ) -> EffectiveSession {
        EffectiveSession(
            key: SessionKey(provider: "claude-code", providerSessionID: "6a6b50ea-24fa-400f"),
            cwd: cwd, workspaceRoot: workspaceRoot, tty: nil, parentPID: nil, processTree: [],
            activity: .working, attention: .seen, confidence: confidence, lifecycle: lifecycle,
            activityChangedAt: base.addingTimeInterval(-240),
            lastObservedAt: base, closedAt: nil, startedAt: startedAt)
    }

    private func lines(_ session: EffectiveSession) -> [String: String] {
        let row = PanelViewModel.rows([session], now: base)[0]
        return Dictionary(uniqueKeysWithValues: row.detail.lines.map { ($0.label, $0.value) })
    }

    func testDetailNamesTheAITheProjectAndBothDurations() {
        let values = lines(session(startedAt: base.addingTimeInterval(-7_200)))
        XCTAssertEqual(values["KI"], "Claude Code")
        XCTAssertEqual(values["Status"], "arbeitet")
        XCTAssertEqual(values["Status seit"], "4m")
        XCTAssertEqual(values["Sitzung"], "2h 0m")
        XCTAssertNil(values["Sitzung läuft seit"], "the bare noun replaced the sentence label")
        XCTAssertNil(values["Zuletzt bestätigt"])
        XCTAssertEqual(values["Projekt"], "AISM", "project shows last path component only")
        XCTAssertNil(values["Chat"])
        XCTAssertNil(values["Verlässlichkeit"])
        XCTAssertNil(values["Begründung"])
        XCTAssertNil(values["Bestätigt durch"])
        XCTAssertNil(values["Fusionswert"])
        XCTAssertNil(values["Hinweis"])
    }

    /// Without provider startedAt, fall back to activityChangedAt so the line
    /// is always present.
    func testSessionRuntimeFallsBackWhenProviderNeverReportedAStart() {
        let values = lines(session(startedAt: nil))
        XCTAssertEqual(values["Sitzung"], "4m")
        XCTAssertNil(values["Zuletzt bestätigt"])
    }

    /// A nested working directory is not a card fact: the project name is.
    func testNestedWorkingDirectoryStaysOutOfTheCard() {
        let values = lines(session(startedAt: nil, cwd: "/repo/AISM/Sources"))
        XCTAssertEqual(values["Projekt"], "AISM")
        XCTAssertNil(values["Arbeitsverzeichnis"])
    }

    func testChatTitleIsCappedToOneLineBudgetWithMiddleCut() {
        let short = String(repeating: "a", count: PanelViewModel.chatTitleCharacterCap)
        XCTAssertEqual(PanelViewModel.cappedChatTitle(short), short)

        let long = "Prüfe Ist-Zustand und Hover-Effekt der Karte und schärfe den Plan gegen das Problem"
        let capped = PanelViewModel.cappedChatTitle(long)
        XCTAssertEqual(capped.count, PanelViewModel.chatTitleCharacterCap)
        XCTAssertTrue(capped.contains("…"))
        XCTAssertTrue(capped.hasPrefix("Prüfe Ist-Zustand"))
        XCTAssertTrue(capped.hasSuffix("das Problem"))

        let s = session(startedAt: nil)
        let row = PanelViewModel.rows([s], now: base, sessionLabels: [s.key.storageKey: long])[0]
        let chat = row.detail.lines.first { $0.label == "Chat" }?.value
        XCTAssertEqual(chat, capped, "the projector applies the cap before the view sees the title")
    }

    func testHoverOmitsDiagnosticsAndHints() {
        let values = lines(session(startedAt: nil, lifecycle: .stale))
        XCTAssertNil(values["Hinweis"])
        XCTAssertNil(values["Verlässlichkeit"])
        XCTAssertNil(values["Begründung"])
        XCTAssertNil(values["Bestätigt durch"])
        XCTAssertNil(values["Fusionswert"])
        XCTAssertNil(values["Chat"])
    }

    /// `SessionInfoView` picks the headline blocks by matching these labels
    /// literally. Renaming them silently breaks the hover window.
    func testStatusAndProjectLabelNamesStayStableForTheHoverLayout() {
        let values = lines(session(startedAt: nil))
        XCTAssertNotNil(values["Status"])
        XCTAssertNotNil(values["Status seit"])
        XCTAssertNotNil(values["Projekt"])
    }

    /// Chat is projection-time only: present when the map has a non-empty value.
    func testDetailIncludesChatOnlyWhenSessionLabelsMapHasKey() {
        let s = session(startedAt: nil)
        let withLabel = PanelViewModel.rows(
            [s], now: base,
            sessionLabels: [s.key.storageKey: "Refactor hover card"])[0]
        let values = Dictionary(
            uniqueKeysWithValues: withLabel.detail.lines.map {
                ($0.label, $0.value)
            })
        XCTAssertEqual(values["Chat"], "Refactor hover card")
        let labels = withLabel.detail.lines.map(\.label)
        XCTAssertEqual(
            labels.firstIndex(of: "Projekt").map { $0 + 1 },
            labels.firstIndex(of: "Chat"),
            "Chat sits immediately under Projekt")
    }

    func testDetailOmitsChatWhenMapMissingEmptyOrWhitespace() {
        let s = session(startedAt: nil)
        XCTAssertNil(lines(s)["Chat"])

        let empty = PanelViewModel.rows(
            [s], now: base,
            sessionLabels: [s.key.storageKey: ""])[0]
        XCTAssertFalse(empty.detail.lines.contains { $0.label == "Chat" })

        let blank = PanelViewModel.rows(
            [s], now: base,
            sessionLabels: [s.key.storageKey: "   "])[0]
        XCTAssertFalse(blank.detail.lines.contains { $0.label == "Chat" })

        let otherKey = PanelViewModel.rows(
            [s], now: base,
            sessionLabels: ["other#id": "Should not appear"])[0]
        XCTAssertFalse(otherKey.detail.lines.contains { $0.label == "Chat" })
    }

    func testTerminalDetailsNeverExposeAttentionState() {
        var value = session(startedAt: nil)
        value.tty = "/dev/ttys007"
        value.attention = .unseen
        let values = lines(value)
        XCTAssertEqual(values["Terminal"], "/dev/ttys007")
        XCTAssertNil(values["Aufmerksamkeit"])
    }

    /// The hover card shows this detail: no line carries
    /// the working directory, nested or not.
    func testDetailNeverContainsTheWorkingDirectory() {
        let values = lines(
            session(
                startedAt: nil, cwd: "/tmp/cwd-fixture/alpha/nested",
                workspaceRoot: "/tmp/cwd-fixture/alpha"))
        XCTAssertEqual(values["Projekt"], "alpha")
        for (label, value) in values {
            XCTAssertFalse(value.contains("cwd-fixture"), "\(label): \(value)")
            XCTAssertFalse(value.contains("nested"), "\(label): \(value)")
        }
    }
}
