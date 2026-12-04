import XCTest
import DomainCore
import Persistence
import SessionStoreKit
import ServerKit
import UIModel
import SessionSourceKit
@testable import AppCore

/// `AppModel.liveUsageFacts(providerID:)` feeds the usage overview, and
/// `setPointerOverRailDot` has to reach the rail order through the model's
/// own display projection, not only through the latch on its own.
@MainActor
final class AppModelUsageFactsTests: XCTestCase {
    final class MemoryStore: StatePersisting, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: MonitorState?
        func loadForWriter() -> MonitorState? { lock.lock(); defer { lock.unlock() }; return stored }
        func save(_ state: MonitorState) throws { lock.lock(); defer { lock.unlock() }; stored = state }
    }

    let base = Date(timeIntervalSince1970: 1000)

    private func inputs() -> DiagnosticsInputs {
        DiagnosticsInputs(
            socketPath: "/tmp/s.sock", listening: { true },
            serverDiagnostics: { ServerDiagnostics() }, accessibilityTrusted: { false },
            hooksInstalled: { true }, hotkeyStatus: { .registered })
    }

    private func waitUntil(_ cond: () -> Bool, _ msg: String = "condition") async {
        // State-based poll interval; completion depends on the published model.
        for _ in 0..<400 { if cond() { return }; try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTFail(msg)
    }

    private func sample(
        input: Int = 0, output: Int = 0, models: [String] = ["m"],
        observedAt offset: TimeInterval, rateLimitedAt: Date? = nil
    ) -> SessionUsageSample {
        SessionUsageSample(
            totalsByModel: Dictionary(
                uniqueKeysWithValues: models.map {
                    ($0, UsageTokenTotals(inputTokens: input, outputTokens: output))
                }),
            scope: .sinceObservationStart,
            observedAt: base.addingTimeInterval(offset),
            rateLimitedAt: rateLimitedAt)
    }

    /// Starts a model on a usage stream, yields one snapshot and waits until
    /// the sentinel provider's facts are visible, so the snapshot is applied.
    private func model(
        with samples: [String: SessionUsageSample], sentinel: String
    ) async -> AppModel {
        let (stream, continuation) = AsyncStream.makeStream(
            of: [String: SessionUsageSample].self)
        let model = AppModel(
            store: SessionStore(persistence: MemoryStore(), now: { self.base }),
            diagnostics: inputs(), now: { self.base }, usageStream: stream)
        await model.start()
        continuation.yield(samples)
        await waitUntil(
            { model.liveUsageFacts(providerID: sentinel) != nil },
            "the usage snapshot never reached the model")
        continuation.finish()
        return model
    }

    // MARK: liveUsageFacts

    func testTheNewestSessionsTotalsAreShownNeverASumAcrossSessions() async {
        let model = await model(
            with: [
                "grok#old": sample(input: 1_000, output: 100, observedAt: 0),
                "grok#new": sample(input: 20, output: 2, models: ["a", "b"], observedAt: 60),
            ], sentinel: "grok")
        let facts = model.liveUsageFacts(providerID: "grok")
        // Two models inside the newest session add up; the older session does not.
        XCTAssertEqual(facts?.totals, UsageTokenTotals(inputTokens: 40, outputTokens: 4))
        model.stop()
    }

    func testOnlyKeysWithTheProviderPrefixAndSeparatorCount() async {
        let model = await model(
            with: [
                "grok#s1": sample(input: 5, observedAt: 0),
                "codex#s2": sample(input: 7_000, observedAt: 120),
                "grokx#s3": sample(
                    input: 9_000, observedAt: 240,
                    rateLimitedAt: base.addingTimeInterval(240)),
            ], sentinel: "grok")
        let facts = model.liveUsageFacts(providerID: "grok")
        XCTAssertEqual(
            facts?.totals, UsageTokenTotals(inputTokens: 5),
            "a newer sample of another provider, or of grokx, must not win")
        XCTAssertNil(facts?.rateLimitedAt, "grokx's rate limit is not grok's")
        XCTAssertEqual(
            model.liveUsageFacts(providerID: "grokx")?.totals,
            UsageTokenTotals(inputTokens: 9_000))
        model.stop()
    }

    func testRateLimitIsTheNewestMarkAcrossTheProvidersSessions() async {
        let early = base.addingTimeInterval(10)
        let late = base.addingTimeInterval(50)
        let model = await model(
            with: [
                // The newest session carries the older mark; the latest mark wins anyway.
                "grok#new": sample(input: 1, observedAt: 90, rateLimitedAt: early),
                "grok#old": sample(input: 1, observedAt: 0, rateLimitedAt: late),
                "grok#none": sample(input: 1, observedAt: 30),
            ], sentinel: "grok")
        XCTAssertEqual(model.liveUsageFacts(providerID: "grok")?.rateLimitedAt, late)
        model.stop()
    }

    func testNoFactsWithoutContent() async {
        let model = await model(
            with: [
                "grok#empty": sample(observedAt: 0),
                "codex#s1": sample(input: 3, observedAt: 0),
            ], sentinel: "codex")
        XCTAssertNil(
            model.liveUsageFacts(providerID: "grok"),
            "zero totals and no rate limit are no facts")
        XCTAssertNil(model.liveUsageFacts(providerID: "gemini"), "no sample at all")
        model.stop()
    }

    // MARK: Rail freeze through the display projection

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ value: Date) { self.value = value }
        var now: Date {
            get { lock.lock(); defer { lock.unlock() }; return value }
            set { lock.lock(); defer { lock.unlock() }; value = newValue }
        }
    }

    private func finish(
        _ id: String, startedAt start: TimeInterval, finishedAt end: TimeInterval,
        on store: SessionStore
    ) async {
        let key = SessionKey(provider: "claude-code", providerSessionID: id)
        for (kind, offset) in [
            (EventKind.userPromptSubmit, start),
            (.notification(.agentCompleted), end),
        ] {
            let stamp = base.addingTimeInterval(offset)
            await store.apply(
                SessionEvent(
                    eventID: UUID().uuidString, schemaVersion: 1, source: .hook,
                    observedAt: stamp, receivedAt: stamp,
                    observation: SessionObservation(key: key, cwd: "/tmp/proj-\(id)"), kind: kind))
        }
    }

    private func storageKeys(_ ids: [String]) -> [String] {
        ids.map { SessionKey(provider: "claude-code", providerSessionID: $0).storageKey }
    }

    func testPointerOverARailDotFreezesTheModelsRowOrderUntilItLeaves() async {
        let clock = Clock(base.addingTimeInterval(100))
        let store = SessionStore(persistence: MemoryStore(), now: { clock.now })
        let model = AppModel(store: store, diagnostics: inputs(), now: { clock.now })
        await model.start()
        await finish("a", startedAt: 0, finishedAt: 60, on: store)
        await finish("b", startedAt: 0, finishedAt: 30, on: store)
        await waitUntil(
            { model.rows.count == 2 && model.rows.allSatisfy { $0.signalState == .finished } },
            "two finished sessions")
        XCTAssertEqual(model.rows.map(\.id), storageKeys(["a", "b"]), "newest finish on the left")

        model.setPointerOverRailDot(true)
        clock.now = base.addingTimeInterval(200)
        await finish("c", startedAt: 0, finishedAt: 150, on: store)
        await waitUntil(
            { model.rows.count == 3 && model.rows.allSatisfy { $0.signalState == .finished } },
            "the third session appears, finished most recently")
        // Past the latch's dwell, so c's finished band is committed and only
        // the freeze can still hold it on the right.
        clock.now = base.addingTimeInterval(200 + PanelOrderLatch.dwell + 1)
        model.refresh()
        XCTAssertEqual(
            model.rows.map(\.id), storageKeys(["a", "b", "c"]),
            "frozen: the shown dots keep their place, the new one is appended")

        model.setPointerOverRailDot(false)
        model.refresh()
        XCTAssertEqual(
            model.rows.map(\.id), storageKeys(["c", "a", "b"]),
            "released: the newest finish moves to the left")
        model.stop()
    }
}
