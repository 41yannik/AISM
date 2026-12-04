import XCTest
import DomainCore
@testable import UIModel

/// Rail order (owner decision 2026-10-02): finished, needsInput, error,
/// backgroundActive, working, uncertain, inactive. The CLI keeps SessionSort.
final class PanelOrderingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 100_000)

    private let expected: [SessionSignalState] = [
        .finished, .needsInput, .error, .backgroundActive, .working, .uncertain, .idle, .inactive,
    ]

    private func key(
        _ id: String, _ state: SessionSignalState, age: TimeInterval = 60,
        started: TimeInterval? = nil
    ) -> PanelOrderKey {
        PanelOrderKey(
            id: id, state: state, enteredAt: now.addingTimeInterval(-age),
            startedAt: started.map { Date(timeIntervalSince1970: $0) })
    }

    // MARK: Pure order

    func testEveryStateHasExactlyOnePlaceAndTheOrderIsTheOwnersOrder() {
        XCTAssertEqual(
            Set(SessionSignalState.allCases), Set(expected),
            "a new state must be placed in the rail order")
        XCTAssertEqual(
            SessionSignalState.allCases.sorted { PanelOrdering.rank($0) < PanelOrdering.rank($1) },
            expected)
        XCTAssertEqual(
            Set(SessionSignalState.allCases.map(PanelOrdering.rank)).count,
            SessionSignalState.allCases.count)
    }

    /// Every ordered pair of bands, with the LATER band carrying the newer
    /// timestamp: the band decides, never the time.
    func testBandPairTableIsExhaustive() {
        for (i, early) in expected.enumerated() {
            for (j, late) in expected.enumerated() where i != j {
                let a = key("a", early, age: 600)
                let b = key("b", late, age: 1)
                XCTAssertEqual(PanelOrdering.precedes(a, b), i < j, "\(early) vs \(late)")
            }
        }
    }

    func testFinishedBandIsNewestFinishFirstAndRestingFollowsFresh() {
        let fresh = key("fresh", .finished, age: 30)
        let resting = key("resting", .finished, age: 12 * 60)
        let older = key("older", .finished, age: 13 * 60)
        XCTAssertEqual(
            PanelOrdering.sorted([older, resting, fresh]).map(\.id),
            ["fresh", "resting", "older"])
    }

    func testEqualTimestampsResolveByStartThenIDAndNeverFlip() {
        let a = key("a", .finished, age: 60, started: 10)
        let b = key("b", .finished, age: 60, started: 20)
        let c = key("c", .finished, age: 60, started: 20)
        let unknownStart = key("0", .finished, age: 60, started: nil)
        let order = PanelOrdering.sorted([unknownStart, c, b, a]).map(\.id)
        XCTAssertEqual(order, ["a", "b", "c", "0"])
        XCTAssertEqual(PanelOrdering.sorted([a, b, c, unknownStart]).map(\.id), order)
    }

    func testUncertainBandIgnoresTimestamps() {
        let x = key("x", .uncertain, age: 5, started: 20)
        let y = key("y", .uncertain, age: 5_000, started: 10)
        XCTAssertEqual(PanelOrdering.sorted([x, y]).map(\.id), ["y", "x"])
        // A moving observation stamp cannot change it.
        let xLater = key("x", .uncertain, age: 0, started: 20)
        XCTAssertEqual(PanelOrdering.sorted([xLater, y]).map(\.id), ["y", "x"])
    }

    func testInactiveIsAlwaysRightmostEvenWithTheNewestStamp() {
        let sorted = PanelOrdering.sorted([
            key("inactive", .inactive, age: 0),
            key("work", .working, age: 9_000),
            key("grey", .uncertain, age: 9_000),
        ])
        XCTAssertEqual(sorted.map(\.id), ["work", "grey", "inactive"])
    }

    func testOrderIsIndependentOfInputOrder() {
        var keys: [PanelOrderKey] = []
        for (index, state) in expected.enumerated() {
            keys.append(key("s\(index)a", state, age: Double(index * 7 % 5) * 60))
            keys.append(key("s\(index)b", state, age: Double(index * 3 % 4) * 60, started: Double(index)))
        }
        let reference = PanelOrdering.sorted(keys).map(\.id)
        var seed: UInt64 = 42
        for _ in 0..<25 {
            var shuffled = keys
            for i in stride(from: shuffled.count - 1, to: 0, by: -1) {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                shuffled.swapAt(i, Int(seed >> 33) % (i + 1))
            }
            XCTAssertEqual(PanelOrdering.sorted(shuffled).map(\.id), reference)
        }
    }

    // MARK: Through the projection

    private func session(
        _ id: String, _ activity: ActivityState,
        confidence: Confidence = .exact, lifecycle: Lifecycle = .live,
        changedAgo: TimeInterval = 60, backgroundAgo: TimeInterval? = nil,
        started: TimeInterval? = nil
    ) -> EffectiveSession {
        EffectiveSession(
            key: SessionKey(provider: "claude-code", providerSessionID: id),
            cwd: "/Users/dev/\(id)", tty: nil, parentPID: nil, processTree: [],
            activity: activity, attention: .seen, confidence: confidence, lifecycle: lifecycle,
            activityChangedAt: now.addingTimeInterval(-changedAgo),
            lastObservedAt: now.addingTimeInterval(-1), closedAt: nil,
            startedAt: started.map { Date(timeIntervalSince1970: $0) },
            firstPromptAt: Date(timeIntervalSince1970: 900),
            backgroundActivityAt: backgroundAgo.map { now.addingTimeInterval(-$0) })
    }

    private func ids(_ rows: [SessionRowModel]) -> [String] {
        rows.map { $0.id.replacingOccurrences(of: "claude-code#", with: "") }
    }

    func testRailShowsTheOwnersOrderForAMixedSet() {
        let rows = PanelViewModel.rows(
            [
                session("violet", .turnFinished, changedAgo: 20 * 60),
                session("red", .working),
                session("grey", .working, lifecycle: .stale),
                session("blue", .turnFinished, changedAgo: 40, backgroundAgo: 10),
                session("orange", .error),
                session("yellow", .needsInput(.question)),
                session("greenOld", .turnFinished, changedAgo: 300),
                session("greenNew", .turnFinished, changedAgo: 20),
            ], now: now)
        XCTAssertEqual(ids(rows), ["greenNew", "greenOld", "yellow", "orange", "blue", "red", "grey", "violet"])
    }

    func testRestingFinishedStaysLeftOfWorking() {
        let rows = PanelViewModel.rows(
            [
                session("work", .working),
                session("resting", .turnFinished, changedAgo: 11 * 60),
            ], now: now)
        XCTAssertEqual(ids(rows), ["resting", "work"])
        XCTAssertTrue(rows[0].isResting)
    }

    func testStaleWorkingIsOrderedAsUncertainNeverAsWorking() {
        let rows = PanelViewModel.rows(
            [
                session("stale", .working, lifecycle: .stale, changedAgo: 1),
                session("work", .working, changedAgo: 500),
            ], now: now)
        XCTAssertEqual(ids(rows), ["work", "stale"])
        XCTAssertEqual(rows[1].signalState, .uncertain)
    }

    func testBackgroundRowsOrderByTheMainFinishNotByTheBackgroundStamp() {
        func order(backgroundOfA: TimeInterval) -> [String] {
            ids(
                PanelViewModel.rows(
                    [
                        session("a", .turnFinished, changedAgo: 60, backgroundAgo: backgroundOfA),
                        session("b", .turnFinished, changedAgo: 30, backgroundAgo: 5),
                    ], now: now))
        }
        XCTAssertEqual(order(backgroundOfA: 80), ["b", "a"])
        XCTAssertEqual(order(backgroundOfA: 1), ["b", "a"], "a newer append must not move the dot")
    }

    func testFutureStampIsClampedAndDoesNotPinTheDotLeft() {
        let rows = PanelViewModel.rows(
            [
                session("future", .turnFinished, changedAgo: -3_600, started: 5),
                session("now", .turnFinished, changedAgo: 0, started: 4),
            ], now: now)
        XCTAssertEqual(rows.compactMap(\.orderKey).map(\.enteredAt), [now, now])
        XCTAssertEqual(ids(rows), ["now", "future"], "clamped to equal, then start time decides")
    }

    // MARK: Latch

    private func rows(_ sessions: [EffectiveSession], at time: Date) -> [SessionRowModel] {
        PanelViewModel.rows(sessions, now: time)
    }

    func testAFlipFlopEverySecondNeverMovesADot() {
        var latch = PanelOrderLatch()
        var placements = Set<Int>()
        for tick in 0..<10 {
            let t = now.addingTimeInterval(Double(tick))
            let flipper = tick % 2 == 0 ? session("b", .working) : session("b", .turnFinished, changedAgo: 1)
            let arranged = latch.arrange(
                rows(
                    [
                        session("a", .turnFinished, changedAgo: 600), flipper,
                        session("c", .working, changedAgo: 900),
                    ], at: t),
                now: t, frozen: false)
            placements.insert(ids(arranged).firstIndex(of: "b")!)
        }
        XCTAssertEqual(placements.count, 1, "b never changed place, got \(placements)")
    }

    func testAStateThatLastsPastTheDwellMovesTheDotExactlyThen() {
        var latch = PanelOrderLatch()
        func tick(_ seconds: Double, bIsWorking: Bool) -> [String] {
            let t = now.addingTimeInterval(seconds)
            let b = bIsWorking ? session("b", .working) : session("b", .turnFinished, changedAgo: 5)
            return ids(
                latch.arrange(
                    rows(
                        [
                            session("a", .turnFinished, changedAgo: 600), b,
                            session("c", .working, changedAgo: 900),
                        ], at: t),
                    now: t, frozen: false))
        }
        XCTAssertEqual(tick(0, bIsWorking: false), ["b", "a", "c"])
        XCTAssertEqual(tick(1, bIsWorking: true), ["b", "a", "c"], "pending, not moved")
        XCTAssertEqual(tick(3.9, bIsWorking: true), ["b", "a", "c"], "dwell not yet reached")
        XCTAssertEqual(tick(4, bIsWorking: true), ["a", "b", "c"], "lasted 3 s: now it moves")
    }

    func testNewAndRemovedSessionsApplyImmediately() {
        var latch = PanelOrderLatch()
        _ = latch.arrange(
            rows([session("a", .turnFinished, changedAgo: 600)], at: now),
            now: now, frozen: false)
        let t = now.addingTimeInterval(1)
        let withNew = latch.arrange(
            rows([session("a", .turnFinished, changedAgo: 601), session("n", .turnFinished, changedAgo: 1)], at: t),
            now: t, frozen: false)
        XCTAssertEqual(ids(withNew), ["n", "a"])
        let t2 = now.addingTimeInterval(2)
        let removed = latch.arrange(
            rows([session("a", .turnFinished, changedAgo: 602)], at: t2), now: t2, frozen: false)
        XCTAssertEqual(ids(removed), ["a"])
    }

    func testFreezeKeepsTheShownOrderAppendsNewDotsAndReleasesAfterwards() {
        var latch = PanelOrderLatch()
        let base = [
            session("a", .turnFinished, changedAgo: 600),
            session("b", .turnFinished, changedAgo: 700),
        ]
        XCTAssertEqual(ids(latch.arrange(rows(base, at: now), now: now, frozen: false)), ["a", "b"])

        // While frozen, b finishes again (would sort left) and a new dot appears.
        let t = now.addingTimeInterval(1)
        let changed = [
            session("a", .turnFinished, changedAgo: 601),
            session("b", .turnFinished, changedAgo: 1),
            session("n", .turnFinished, changedAgo: 2),
        ]
        XCTAssertEqual(ids(latch.arrange(rows(changed, at: t), now: t, frozen: true)), ["a", "b", "n"])

        let t2 = now.addingTimeInterval(2)
        let released = [
            session("a", .turnFinished, changedAgo: 602),
            session("b", .turnFinished, changedAgo: 2),
            session("n", .turnFinished, changedAgo: 3),
        ]
        XCTAssertEqual(ids(latch.arrange(rows(released, at: t2), now: t2, frozen: false)), ["b", "n", "a"])
    }

    func testRowsWithoutAnOrderKeyPassThroughUntouched() {
        var latch = PanelOrderLatch()
        let handBuilt = [
            SessionRowModel(
                id: "z", signalState: .working, name: "z", activityLabel: "",
                durationText: "", confidenceText: "", accessibilityLabel: ""),
            SessionRowModel(
                id: "a", signalState: .finished, name: "a", activityLabel: "",
                durationText: "", confidenceText: "", accessibilityLabel: ""),
        ]
        XCTAssertEqual(latch.arrange(handBuilt, now: now, frozen: false).map(\.id), ["z", "a"])
    }

    func testBoardLegendFollowsTheRailOrder() {
        XCTAssertEqual(
            SessionBoardLabels.legendOrder,
            expected.filter { $0 != .idle })
    }
}
