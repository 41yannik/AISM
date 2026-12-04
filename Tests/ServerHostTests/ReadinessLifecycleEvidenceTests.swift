import XCTest
import DomainCore
import LifecycleKit
import SessionSourceKit
import SessionStoreKit
import Persistence

/// RF-01 composes the real scanner, reducer, lifecycle driver and projector.
/// Provider names exercise the common contract, not real client delivery.
final class ReadinessLifecycleEvidenceTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private actor StateBox {
        var state = MonitorState.empty
        func apply(_ event: SessionEvent) { state = Reducer.reduce(state, event) }
        func read() -> MonitorState { state }
        func snapshots() -> [SessionSnapshot] { SessionSnapshotBuilder.snapshots(from: state) }
        func restart(at date: Date) { state = Reducer.markingAllLiveStale(state, at: date) }
    }

    private struct Probe: ProcessProbing {
        let alive: Bool
        func isAlive(_ identity: ProcessIdentity) -> Bool { alive }
    }

    private struct IdentityProbe: ProcessProbing {
        let liveIdentities: [ProcessIdentity]
        func isAlive(_ identity: ProcessIdentity) -> Bool { liveIdentities.contains(identity) }
    }

    private final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var instant: Date
        init(_ instant: Date) { self.instant = instant }
        func now() -> Date { lock.lock(); defer { lock.unlock() }; return instant }
        func set(_ instant: Date) { lock.lock(); defer { lock.unlock() }; self.instant = instant }
    }

    private func observed(
        _ key: SessionKey, phase: TurnPhase = .modelCallInFlight,
        basis: ObservationBasis = .structural, holdsProcess: Bool = true
    ) -> ObservedSession {
        ObservedSession(
            key: key, pid: holdsProcess ? 4242 : nil, processStartTimeMicros: holdsProcess ? 100 : nil,
            cwd: "/fixture/project", workspaceRoot: "/fixture/project", startedAt: base,
            phase: phase, phaseAt: base,
            transcriptAdvancedAt: base, transcriptSize: 100, basis: basis)
    }

    private func replay(
        provider: String, readable: Bool, alive: Bool,
        duration: Int = 450, brieflyMissing: Bool = false
    )
        async -> [Int: SessionRecordV3]
    {
        let key = SessionKey(provider: provider, providerSessionID: "fixture-session")
        let box = StateBox()
        let driver = LifecycleDriver(
            probe: Probe(alive: alive),
            snapshot: { await box.snapshots() }, apply: { await box.apply($0) })
        var ledger = ObservationLedger.empty
        var records: [Int: SessionRecordV3] = [:]
        for seconds in stride(from: 0, through: duration, by: 30) {
            let now = base.addingTimeInterval(Double(seconds))
            let state = await box.read()
            let present = seconds == 0 || (brieflyMissing && seconds >= 60)
            let output = LocalSourceScanner.diff(
                previous: ledger,
                results: [
                    (
                        provider,
                        ScanResult(
                            sessions: present ? [observed(key)] : [],
                            rosterReadable: seconds == 0 || readable)
                    )
                ],
                knownKeys: Set(state.sessions.keys),
                endedKeys: Set(
                    state.sessions.values.compactMap {
                        if case .ended = $0.evidence.liveness.assessment { return $0.identity.key.storageKey }
                        return nil
                    }), now: now)
            ledger = output.ledger
            for event in output.events { await box.apply(event) }
            await driver.tick(now: now)
            records[seconds] = await box.read().sessions[key.storageKey]
        }
        return records
    }

    private func replayPersistentFinishedRoster(
        provider: String, scanFirst: Bool,
        alive: Bool
    ) async throws
        -> [Int: SessionRecordV3]
    {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-finished-roster-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let clock = TestClock(base)
        let store = SessionStore(
            persistence: FileStateStore(fileURL: directory.appendingPathComponent("state.json")),
            flushInterval: 0, now: { clock.now() })
        let key = SessionKey(provider: provider, providerSessionID: "persistent-finished")
        let finished = observed(key, phase: .turnFinished)
        let initial = LocalSourceScanner.diff(
            previous: .empty,
            results: [(provider, ScanResult(sessions: [finished], rosterReadable: true))],
            knownKeys: [], endedKeys: [], now: base)
        for event in initial.events { await store.apply(event) }
        var ledger = initial.ledger
        let driver = LifecycleDriver(
            probe: Probe(alive: alive),
            snapshot: { SessionSnapshotBuilder.snapshots(from: await store.snapshot()) },
            apply: { await store.apply($0) })
        var records: [Int: SessionRecordV3] = [:]
        // Continue unchanged scans well past the default 300 s end horizon.
        for seconds in stride(from: 0, through: 600, by: 30) {
            let now = base.addingTimeInterval(Double(seconds))
            clock.set(now)
            if !scanFirst { await driver.tick(now: now) }
            let state = await store.snapshot()
            let unchanged = observed(key, phase: .turnFinished, basis: .unchanged)
            let scan = LocalSourceScanner.diff(
                previous: ledger,
                results: [(provider, ScanResult(sessions: [unchanged], rosterReadable: true))],
                knownKeys: Set(state.sessions.keys),
                endedKeys: Set(
                    state.sessions.values.compactMap {
                        if case .ended = $0.evidence.liveness.assessment { return $0.identity.key.storageKey }
                        return nil
                    }), now: now)
            ledger = scan.ledger
            for event in scan.events { await store.apply(event) }
            if scanFirst { await driver.tick(now: now) }
            records[seconds] = await store.snapshot().sessions[key.storageKey]
        }
        return records
    }

    func testPersistentFinishedRosterCannotResetDeadProcessRecoveryInEitherTickOrder() async throws {
        for provider in ["codex", "qwen-code"] {
            for scanFirst in [true, false] {
                let context = "\(provider), scanFirst=\(scanFirst)"
                let records = try await replayPersistentFinishedRoster(
                    provider: provider, scanFirst: scanFirst, alive: false)
                let missingAt = base.addingTimeInterval(90)
                for seconds in stride(from: 90, through: 390, by: 30) {
                    let record = try XCTUnwrap(records[seconds], context)
                    XCTAssertEqual(
                        record.evidence.liveness.assessment,
                        .staleSuspected(reason: .processMissing, since: missingAt), context)
                    XCTAssertEqual(record.evidence.liveness.observedAt, missingAt, context)
                    XCTAssertEqual(
                        SessionProjector.project(
                            record,
                            now: base.addingTimeInterval(Double(seconds))
                        ).lifecycle, .stale, context)
                }
                let hiddenAt = base.addingTimeInterval(180)
                let hiddenRecord = try XCTUnwrap(records[180], context)
                for hidden in [
                    SessionProjector.project(hiddenRecord, now: hiddenAt),
                    SessionProjector.projectLegacy(hiddenRecord, now: hiddenAt),
                ] {
                    XCTAssertFalse(SessionSort.shouldPresent(hidden, now: hiddenAt), context)
                }
                for seconds in stride(from: 420, through: 600, by: 30) {
                    let record = try XCTUnwrap(records[seconds], context)
                    let now = base.addingTimeInterval(Double(seconds))
                    XCTAssertEqual(SessionProjector.project(record, now: now).lifecycle, .closed, context)
                    XCTAssertEqual(SessionProjector.projectLegacy(record, now: now).lifecycle, .closed, context)
                }
            }
        }
    }

    func testPersistentFinishedRosterDoesNotEndMatchingLiveIdleProcess() async throws {
        for scanFirst in [true, false] {
            let records = try await replayPersistentFinishedRoster(
                provider: "codex", scanFirst: scanFirst, alive: true)
            for record in records.values {
                XCTAssertEqual(record.evidence.liveness.assessment, .live)
            }
        }
    }

    func testRF01ReadableRosterAndDeadProcessHideThenCloseAcrossProviderKeys() async throws {
        for provider in ["claude-code", "codex", "gemini-cli", "grok", "kimi-code", "qwen-code", "opencode"] {
            let records = await replay(provider: provider, readable: true, alive: false)
            let before = try XCTUnwrap(records[60], provider)
            XCTAssertEqual(before.evidence.liveness.assessment, .live, provider)
            let hidden = SessionProjector.projectLegacy(
                try XCTUnwrap(records[180]),
                now: base.addingTimeInterval(180))
            XCTAssertFalse(SessionSort.shouldPresent(hidden, now: base.addingTimeInterval(180)), provider)
            let ended = SessionProjector.projectLegacy(
                try XCTUnwrap(records[420]),
                now: base.addingTimeInterval(420))
            XCTAssertEqual(ended.lifecycle, .closed, provider)
        }
    }

    func testRF01UnreadableRosterCannotPreventKnownDeadProcessRecovery() async throws {
        let records = await replay(provider: "grok", readable: false, alive: false)
        XCTAssertEqual(try XCTUnwrap(records[60]).evidence.liveness.assessment, .live)
        XCTAssertEqual(
            try XCTUnwrap(records[90]).evidence.liveness.assessment,
            .staleSuspected(reason: .processMissing, since: base.addingTimeInterval(90)))
        let hiddenAt = base.addingTimeInterval(180)
        XCTAssertFalse(
            SessionSort.shouldPresent(
                SessionProjector.projectLegacy(
                    try XCTUnwrap(records[180]), now: hiddenAt), now: hiddenAt))
        let ended = SessionProjector.projectLegacy(
            try XCTUnwrap(records[420]),
            now: base.addingTimeInterval(420))
        XCTAssertEqual(ended.lifecycle, .closed)
    }

    func testRF01UnreadableRosterDoesNotCloseALiveProcessAfterThreeHours() async throws {
        let records = await replay(provider: "grok", readable: false, alive: true, duration: 10_800)
        let record = try XCTUnwrap(records[10_800])
        XCTAssertEqual(
            record.evidence.liveness.assessment, .live,
            "missing file/window evidence alone is not a process-end verdict")
        let projected = SessionProjector.projectLegacy(record, now: base.addingTimeInterval(10_800))
        XCTAssertNotEqual(
            projected.confidence,
            .exact, "process liveness must not make old activity exact")
        XCTAssertEqual(projected.lifecycle, .stale)
        XCTAssertFalse(
            SessionSort.shouldPresent(projected, now: base.addingTimeInterval(10_800)),
            "the expiry-stale backstop refutes an indefinitely visible row in this specific scenario")
    }

    func testRF01ShortRosterChurnDoesNotEndALiveSession() async throws {
        let records = await replay(provider: "grok", readable: true, alive: true, brieflyMissing: true)
        XCTAssertEqual(try XCTUnwrap(records[450]).evidence.liveness.assessment, .live)
        XCTAssertFalse(
            records.values.contains {
                if case .ended = $0.evidence.liveness.assessment { return true }; return false
            })
    }

    func testRF01RecoveryWithoutIdentityHasSeparateHideAndStateEndClocks() throws {
        let key = SessionKey(provider: "grok", providerSessionID: "fixture-unbound")
        let event = SessionEvent(
            eventID: "start", schemaVersion: 1, source: .hook,
            observedAt: base, receivedAt: base, observation: SessionObservation(key: key),
            kind: .userPromptSubmit)
        var state = Reducer.markingAllLiveStale(Reducer.reduce(.empty, event), at: base)
        var coordinator = LifecycleCoordinator()
        let atHide = base.addingTimeInterval(1_801)
        let projection = SessionProjector.projectLegacy(try XCTUnwrap(state.sessions[key.storageKey]), now: atHide)
        XCTAssertFalse(SessionSort.shouldPresent(projection, now: atHide))
        XCTAssertTrue(
            coordinator.handle(
                .reconciliationTick,
                sessions: SessionSnapshotBuilder.snapshots(from: state), now: atHide
            ).isEmpty)
        let atEnd = base.addingTimeInterval(14_401)
        for event in coordinator.handle(
            .reconciliationTick,
            sessions: SessionSnapshotBuilder.snapshots(from: state), now: atEnd)
        {
            state = Reducer.reduce(state, event)
        }
        XCTAssertEqual(
            SessionProjector.projectLegacy(try XCTUnwrap(state.sessions[key.storageKey]), now: atEnd).lifecycle,
            .closed)
    }

    /// A fresh scanner has no disappearance ledger. Exercise an actual state
    /// file and SessionStore bootstrap so recovery cannot accidentally rely on
    /// the warm-scanner path used by the other replay cases.
    private func replayColdStart(
        readable: Bool, alive: Bool,
        liveIdentities: [ProcessIdentity]? = nil
    ) async throws
        -> [Int: SessionRecordV3]
    {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-readiness-restart-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = FileStateStore(fileURL: directory.appendingPathComponent("state.json"))
        let key = SessionKey(provider: "grok", providerSessionID: "fixture-restart")
        var persisted = MonitorState.empty
        let initial = LocalSourceScanner.diff(
            previous: .empty,
            results: [("grok", ScanResult(sessions: [observed(key)], rosterReadable: true))],
            knownKeys: [], endedKeys: [], now: base)
        for event in initial.events { persisted = Reducer.reduce(persisted, event) }
        try persistence.save(persisted)
        let restartAt = base.addingTimeInterval(30)
        let clock = TestClock(restartAt)
        let store = SessionStore(persistence: persistence, flushInterval: 0, now: { clock.now() })
        let recovered = await store.snapshot()
        let recoveredRecord = try XCTUnwrap(recovered.sessions[key.storageKey])
        XCTAssertEqual(
            recoveredRecord.evidence.liveness.assessment,
            .staleSuspected(reason: .recovery, since: restartAt))
        XCTAssertEqual(
            recoveredRecord.identity.process,
            ProcessIdentity(pid: 4242, startTimeMicros: 100))

        let driver = LifecycleDriver(
            probe: IdentityProbe(
                liveIdentities: liveIdentities
                    ?? (alive
                        ? [ProcessIdentity(pid: 4242, startTimeMicros: 100)] : [])),
            snapshot: { SessionSnapshotBuilder.snapshots(from: await store.snapshot()) },
            apply: { await store.apply($0) })
        var records: [Int: SessionRecordV3] = [:]
        var ledger = ObservationLedger.empty
        for seconds in stride(from: 0, through: 420, by: 30) {
            let now = restartAt.addingTimeInterval(Double(seconds))
            clock.set(now)
            let snapshot = await store.snapshot()
            let scan = LocalSourceScanner.diff(
                previous: ledger,
                results: [("grok", ScanResult(sessions: [], rosterReadable: readable))],
                knownKeys: Set(snapshot.sessions.keys), endedKeys: [], now: now)
            ledger = scan.ledger
            XCTAssertTrue(
                scan.events.isEmpty,
                "a cold scanner must not invent disappearance for a key it never observed")
            await driver.tick(now: now)
            records[seconds] = await store.snapshot().sessions[key.storageKey]
        }
        let reloaded = try XCTUnwrap(persistence.loadForWriter())
        XCTAssertEqual(
            reloaded.sessions[key.storageKey]?.evidence.liveness.assessment,
            records[420]?.evidence.liveness.assessment,
            "the verified lifecycle must survive a subsequent state-file read")
        return records
    }

    func testRF01ColdRestartWithReadableEmptyRosterEndsKnownDeadProcess() async throws {
        try await assertColdRestartEndsKnownDeadProcess(readable: true)
    }

    func testRF01ColdRestartWithUnreadableRosterEndsKnownDeadProcess() async throws {
        try await assertColdRestartEndsKnownDeadProcess(readable: false)
    }

    func testRF01ColdRestartRejectsALiveReusedPIDWithDifferentStartTime() async throws {
        try await assertColdRestartEndsKnownDeadProcess(
            readable: false,
            liveIdentities: [ProcessIdentity(pid: 4242, startTimeMicros: 999)])
    }

    private func assertColdRestartEndsKnownDeadProcess(
        readable: Bool,
        liveIdentities: [ProcessIdentity]? = nil
    ) async throws {
        let records = try await replayColdStart(readable: readable, alive: false, liveIdentities: liveIdentities)
        XCTAssertEqual(
            try XCTUnwrap(records[60]).evidence.liveness.assessment,
            .staleSuspected(reason: .recovery, since: base.addingTimeInterval(30)))
        XCTAssertEqual(
            try XCTUnwrap(records[90]).evidence.liveness.assessment,
            .staleSuspected(reason: .processMissing, since: base.addingTimeInterval(120)))
        let hiddenAt = base.addingTimeInterval(210)
        let hidden = SessionProjector.projectLegacy(try XCTUnwrap(records[180]), now: hiddenAt)
        XCTAssertFalse(SessionSort.shouldPresent(hidden, now: hiddenAt))
        let endedAt = base.addingTimeInterval(450)
        let ended = SessionProjector.projectLegacy(try XCTUnwrap(records[420]), now: endedAt)
        XCTAssertEqual(ended.lifecycle, .closed)
    }

    func testRF01ColdRestartReconfirmsTheMatchingLiveProcessWithoutRoster() async throws {
        let records = try await replayColdStart(readable: false, alive: true)
        XCTAssertEqual(records.count, 15)
        for record in records.values {
            XCTAssertEqual(record.evidence.liveness.assessment, .live)
        }
    }

    func testRF01ProcessGenerationReplacementGetsItsOwnMissingGrace() async throws {
        let key = SessionKey(provider: "grok", providerSessionID: "fixture-generation")
        let box = StateBox()
        let driver = LifecycleDriver(
            probe: Probe(alive: false),
            snapshot: { await box.snapshots() }, apply: { await box.apply($0) })
        var records: [Int: SessionRecordV3] = [:]
        for seconds in stride(from: 0, through: 150, by: 30) {
            let now = base.addingTimeInterval(Double(seconds))
            if seconds == 0 || seconds == 60 {
                await box.apply(
                    SessionEvent(
                        eventID: "generation-\(seconds)", schemaVersion: 1,
                        source: .hook, observedAt: now, receivedAt: now,
                        observation: SessionObservation(
                            key: key, parentPID: 4242,
                            processTree: [4242], processStartTimeMicros: seconds == 0 ? 100 : 200),
                        kind: .userPromptSubmit))
            }
            await driver.tick(now: now)
            records[seconds] = await box.read().sessions[key.storageKey]
        }
        for seconds in [60, 90, 120] {
            let record = try XCTUnwrap(records[seconds])
            XCTAssertEqual(record.identity.process, ProcessIdentity(pid: 4242, startTimeMicros: 200))
            XCTAssertEqual(
                record.evidence.liveness.assessment, .live,
                "the previous generation's missing interval must not kill its replacement")
        }
        XCTAssertEqual(
            try XCTUnwrap(records[150]).evidence.liveness.assessment,
            .staleSuspected(reason: .processMissing, since: base.addingTimeInterval(150)))
    }

    // MARK: - A8/A9: a hook-bound session whose process is gone

    private final class SwitchableProbe: ProcessProbing, @unchecked Sendable {
        private let lock = NSLock()
        private var alive: Bool
        init(alive: Bool) { self.alive = alive }
        func set(alive: Bool) { lock.lock(); self.alive = alive; lock.unlock() }
        func isAlive(_ identity: ProcessIdentity) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return alive
        }
    }

    private struct HookBoundFixture {
        let key = SessionKey(provider: "claude-code", providerSessionID: "a9-hook-bound")
        let box = StateBox()
        let probe: SwitchableProbe
        let driver: LifecycleDriver
        let base: Date

        init(base: Date, alive: Bool) {
            self.base = base
            let box = self.box
            let probe = SwitchableProbe(alive: alive)
            self.probe = probe
            self.driver = LifecycleDriver(
                probe: probe, tickInterval: 30,
                snapshot: { await box.snapshots() }, apply: { await box.apply($0) })
        }

        func hook(at seconds: Double, id: String) async {
            let at = base.addingTimeInterval(seconds)
            await box.apply(
                SessionEvent(
                    eventID: id, schemaVersion: 1,
                    source: .hook, observedAt: at, receivedAt: at,
                    observation: SessionObservation(
                        key: key, parentPID: 4242,
                        processTree: [4242], processStartTimeMicros: 100),
                    kind: .userPromptSubmit))
        }

        func tick(at seconds: Double) async { await driver.tick(now: base.addingTimeInterval(seconds)) }

        func project(at seconds: Double) async throws -> EffectiveSession {
            let state = await box.read()
            let record = try XCTUnwrap(state.sessions[key.storageKey])
            return SessionProjector.project(record, now: base.addingTimeInterval(seconds))
        }

        /// The user-visible projection in the default `.shadow` rollout mode
        /// (AppModel.swift:185, SessionDisplayProjection.swift:41-42).
        func projectLegacy(at seconds: Double) async throws -> EffectiveSession {
            let state = await box.read()
            let record = try XCTUnwrap(state.sessions[key.storageKey])
            return SessionProjector.projectLegacy(record, now: base.addingTimeInterval(seconds))
        }

        func record() async throws -> SessionRecordV3 {
            let state = await box.read()
            return try XCTUnwrap(state.sessions[key.storageKey])
        }
    }

    /// Production writes the history kind as the raw literal "wake"
    /// (Sources/DomainCore/Reducer.swift:693); there is no shared symbol.
    private static let wakeHistoryKind = "wake"

    /// Ticks every 30 s (gap <= 2 * tickInterval) so no synthetic wake appears.
    private func assertNoWake(_ record: SessionRecordV3, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(
            record.history.entries.contains { $0.kind == Self.wakeHistoryKind },
            "a tick gap must not turn into a synthetic wake", file: file, line: line)
    }

    /// Control: the check above has power. One gap above 2 x tickInterval (60 s)
    /// makes the driver emit a wake (LifecycleDriver.swift:36-43).
    func testA9ControlATickGapAbove2xIntervalProducesTheWakeEntry() async throws {
        let f = HookBoundFixture(base: base, alive: true)
        await f.hook(at: 0, id: "a9-c1")
        await f.tick(at: 0)
        await f.tick(at: 100)
        let record = try await f.record()
        XCTAssertTrue(
            record.history.entries.contains { $0.kind == Self.wakeHistoryKind },
            "a gap of 100 s with a 30 s interval must record a wake")
    }

    func testA9HookBoundSessionIsHeuristicAfterTheFirstMissedTick() async throws {
        let f = HookBoundFixture(base: base, alive: false)
        await f.hook(at: 0, id: "a9-h1")
        let before = try await f.project(at: 0)
        XCTAssertEqual(before.confidence, .exact, "before any probe the hook is exact")
        await f.tick(at: 0)
        let projected = try await f.project(at: 1)
        XCTAssertEqual(projected.lifecycle, .live, "one miss is not yet a verdict")
        XCTAssertEqual(projected.confidence, .heuristic, "a failed probe must not keep the row exact")
        let legacy = try await f.projectLegacy(at: 1)
        XCTAssertEqual(legacy.lifecycle, .live)
        XCTAssertEqual(legacy.confidence, .heuristic, "the user-visible legacy projection agrees")
        let afterMiss = try await f.record()
        XCTAssertNotNil(afterMiss.evidence.liveness.processUnconfirmedSince)
        await f.tick(at: 30)
        let inGrace = try await f.project(at: 31)
        XCTAssertEqual(inGrace.lifecycle, .live, "inside the 60 s grace")
        assertNoWake(try await f.record())
    }

    func testA9HookBoundSessionIsStaleAfter61SecondsWithoutEvidence() async throws {
        let f = HookBoundFixture(base: base, alive: false)
        await f.hook(at: 0, id: "a9-s1")
        for seconds in [0.0, 30, 60] { await f.tick(at: seconds) }
        let atSixty = try await f.project(at: 60)
        XCTAssertEqual(atSixty.lifecycle, .live, "60 s is not past the grace")
        await f.tick(at: 61)
        let projected = try await f.project(at: 61)
        XCTAssertEqual(projected.lifecycle, .stale)
        XCTAssertEqual(projected.staleReason, .processMissing)
        XCTAssertNotEqual(projected.confidence, .exact)
        let legacy = try await f.projectLegacy(at: 61)
        XCTAssertEqual(legacy.lifecycle, .stale)
        XCTAssertNotEqual(legacy.confidence, .exact)
        assertNoWake(try await f.record())
    }

    func testA9FreshHookAfterStaleIsExactAgainAndAnOlderHookIsNot() async throws {
        let f = HookBoundFixture(base: base, alive: false)
        await f.hook(at: 0, id: "a9-r1")
        for seconds in [0.0, 30, 60, 61] { await f.tick(at: seconds) }
        let atVerdict = try await f.project(at: 61)
        XCTAssertEqual(atVerdict.lifecycle, .stale)

        // Rule 4: a delayed hook that was observed before the verdict cannot clear it.
        await f.hook(at: 10, id: "a9-r-old")
        let afterOld = try await f.project(at: 62)
        XCTAssertEqual(
            afterOld.lifecycle, .stale,
            "older evidence never overrides the fresher process verdict")

        // A fresh hook from the live process, confirmed by the next probe.
        f.probe.set(alive: true)
        await f.hook(at: 70, id: "a9-r-new")
        await f.tick(at: 90)
        let projected = try await f.project(at: 91)
        XCTAssertEqual(projected.lifecycle, .live)
        XCTAssertEqual(projected.confidence, .exact)
        let finalRecord = try await f.record()
        XCTAssertNil(finalRecord.evidence.liveness.processUnconfirmedSince)
        assertNoWake(try await f.record())
    }

    /// Negative half: a fresh hook alone does not restore "exact" while the
    /// probe keeps failing (rule 1).
    func testA9FreshHookWithADeadProbeIsNotExact() async throws {
        let f = HookBoundFixture(base: base, alive: false)
        await f.hook(at: 0, id: "a9-n1")
        for seconds in [0.0, 30, 60, 61] { await f.tick(at: seconds) }
        await f.hook(at: 70, id: "a9-n-new")
        await f.tick(at: 90)
        let projected = try await f.project(at: 91)
        XCTAssertNotEqual(projected.confidence, .exact)
        let legacy = try await f.projectLegacy(at: 91)
        XCTAssertNotEqual(legacy.confidence, .exact)
        // Pinned actual behaviour: the hook revives the lifecycle, the probe at
        // t=90 fails again past the original 60 s grace (the missing clock
        // belongs to the same process identity), so the row is stale once more.
        XCTAssertEqual(projected.lifecycle, .stale)
        XCTAssertEqual(projected.staleReason, .processMissing)
        XCTAssertEqual(legacy.lifecycle, .stale)
        let record = try await f.record()
        assertNoWake(record)
    }

    /// Second case: the probe sees the process alive but no fresh hook arrived.
    /// A probe proves the process exists, not what it is doing, so the revival
    /// restores the lifecycle but never `.exact` on the 90 s old "working"
    /// claim (AGENTS rule 1), in both projection paths.
    func testA9ProbeRevivalWithoutFreshHook_staysHeuristic() async throws {
        let f = HookBoundFixture(base: base, alive: false)
        await f.hook(at: 0, id: "a9-p1")
        for seconds in [0.0, 30, 60, 61] { await f.tick(at: seconds) }
        f.probe.set(alive: true)
        await f.tick(at: 90)
        let record = try await f.record()
        let projected = try await f.project(at: 91)
        let legacy = try await f.projectLegacy(at: 91)
        XCTAssertEqual(record.evidence.liveness.assessment, .live)
        XCTAssertNil(record.evidence.liveness.processUnconfirmedSince)
        XCTAssertEqual(record.evidence.liveness.source, .system)
        XCTAssertEqual(projected.lifecycle, .live)
        XCTAssertEqual(projected.activity, .working, "the claim survives, only its grade drops")
        XCTAssertNotEqual(projected.confidence, .exact)
        XCTAssertEqual(projected.confidence, .heuristic)
        XCTAssertEqual(legacy.lifecycle, .live)
        XCTAssertNotEqual(legacy.confidence, .exact)
        XCTAssertEqual(legacy.confidence, .heuristic)
        // A later healthy probe does not lift the cap either.
        await f.tick(at: 120)
        let laterProjected = try await f.project(at: 121)
        let laterLegacy = try await f.projectLegacy(at: 121)
        XCTAssertNotEqual(laterProjected.confidence, .exact)
        XCTAssertNotEqual(laterLegacy.confidence, .exact)
        assertNoWake(try await f.record())
    }

    /// Positive half of A10: a hook newer than the revival is fresh evidence
    /// about the session state itself and restores `.exact` in both paths.
    func testA10FreshHookAfterProbeRevivalRestoresExact() async throws {
        let f = HookBoundFixture(base: base, alive: false)
        await f.hook(at: 0, id: "a10-f1")
        for seconds in [0.0, 30, 60, 61] { await f.tick(at: seconds) }
        f.probe.set(alive: true)
        await f.tick(at: 90)
        let capped = try await f.project(at: 91)
        XCTAssertEqual(capped.confidence, .heuristic, "precondition: capped")
        await f.hook(at: 100, id: "a10-f-new")
        let projected = try await f.project(at: 101)
        let legacy = try await f.projectLegacy(at: 101)
        XCTAssertEqual(projected.lifecycle, .live)
        XCTAssertEqual(projected.confidence, .exact)
        XCTAssertEqual(legacy.lifecycle, .live)
        XCTAssertEqual(legacy.confidence, .exact)
        // The next healthy probe keeps it: no doubt is pending any more.
        await f.tick(at: 120)
        let laterProjected = try await f.project(at: 121)
        let laterLegacy = try await f.projectLegacy(at: 121)
        XCTAssertEqual(laterProjected.confidence, .exact)
        XCTAssertEqual(laterLegacy.confidence, .exact)
        assertNoWake(try await f.record())
    }

    /// A10 review F1: a hook observed before the stale verdict (t=50 < 61)
    /// but delivered after the probe revived the row must not restore exact.
    /// Only a hook observed after the doubt (t=70) does.
    func testA10LatePreDoubtHookAfterProbeRevivalStaysHeuristic() async throws {
        let f = HookBoundFixture(base: base, alive: false)
        await f.hook(at: 0, id: "a10-l1")
        for seconds in [0.0, 30, 60, 61] { await f.tick(at: seconds) }
        f.probe.set(alive: true)
        await f.tick(at: 90)
        let capped = try await f.project(at: 91)
        XCTAssertEqual(capped.confidence, .heuristic, "precondition: capped")

        await f.hook(at: 50, id: "a10-l-buffered")
        let projected = try await f.project(at: 92)
        let legacy = try await f.projectLegacy(at: 92)
        XCTAssertEqual(projected.lifecycle, .live)
        XCTAssertNotEqual(projected.confidence, .exact)
        XCTAssertEqual(projected.confidence, .heuristic)
        XCTAssertNotEqual(legacy.confidence, .exact)
        XCTAssertEqual(legacy.confidence, .heuristic)
        let record = try await f.record()
        XCTAssertFalse(
            record.evidence.statusLedger.isEmpty,
            "the first hook must have written a status, or the ledger check below is vacuous")
        XCTAssertTrue(record.evidence.statusLedger.values.allSatisfy { $0.confidence == .heuristic })

        await f.hook(at: 70, id: "a10-l-fresh")
        let restored = try await f.project(at: 93)
        let restoredLegacy = try await f.projectLegacy(at: 93)
        XCTAssertEqual(restored.confidence, .exact)
        XCTAssertEqual(restoredLegacy.confidence, .exact)
        assertNoWake(try await f.record())
    }

    // MARK: - PA-01: process-death sweep (T-009)

    private struct DeathShape {
        var name: String
        /// The first lifecycle tick that can see the dead process.
        var anchor: Int
        /// The monitor does not run inside this window. At its upper bound the
        /// replay stands in for a relaunch: a new lifecycle driver, an empty
        /// ledger and the launch recovery mark.
        var outage: Range<Int>?
        /// What the roster reports at second `t` once the process is gone;
        /// `basis` is what an adapter reports for a kept entry (structural
        /// without a ledger).
        var after: (_ key: SessionKey, _ basis: ObservationBasis, _ t: Int) -> ScanResult
    }

    /// A bound session (pid 4242) whose process is alive until t=60 and dead
    /// from then on. `identifiedKeys` comes from the store exactly as
    /// `ServerHost` derives it.
    private func replayProcessDeath(
        provider: String, phase: TurnPhase, shape: DeathShape, scanFirst: Bool, duration: Int
    ) async -> [Int: SessionRecordV3] {
        let key = SessionKey(provider: provider, providerSessionID: "pa01-sweep")
        let box = StateBox()
        let probe = SwitchableProbe(alive: true)
        func newDriver() -> LifecycleDriver {
            LifecycleDriver(probe: probe, snapshot: { await box.snapshots() }, apply: { await box.apply($0) })
        }
        var driver = newDriver()
        var ledger = ObservationLedger.empty
        var records: [Int: SessionRecordV3] = [:]
        for seconds in stride(from: 0, through: duration, by: 30) {
            if let outage = shape.outage, outage.contains(seconds) { continue }
            let now = base.addingTimeInterval(Double(seconds))
            if seconds >= 60 { probe.set(alive: false) }
            if seconds == shape.outage?.upperBound {
                // A relaunch builds a new driver, so no wake from the gap.
                await box.restart(at: now)
                driver = newDriver()
                ledger = .empty
            }
            if !scanFirst { await driver.tick(now: now) }
            let state = await box.read()
            let basis: ObservationBasis = ledger.entries[key.storageKey] == nil ? .structural : .unchanged
            let result =
                seconds < 60
                ? ScanResult(sessions: [observed(key, phase: phase, basis: basis)], rosterReadable: true)
                : shape.after(key, basis, seconds)
            let output = LocalSourceScanner.diff(
                previous: ledger,
                results: [(provider, result)],
                knownKeys: Set(state.sessions.keys),
                endedKeys: Set(
                    state.sessions.values.compactMap {
                        if case .ended = $0.evidence.liveness.assessment { return $0.identity.key.storageKey }
                        return nil
                    }),
                identifiedKeys: Set(
                    state.sessions.values.compactMap {
                        $0.identity.process != nil ? $0.identity.key.storageKey : nil
                    }),
                now: now)
            ledger = output.ledger
            for event in output.events { await box.apply(event) }
            if scanFirst { await driver.tick(now: now) }
            records[seconds] = await box.read().sessions[key.storageKey]
        }
        return records
    }

    /// PA-01 (2026-09-14): Codex and Qwen rows stayed visible as
    /// `stale(processMissing)` about 500 s after their process exited, because
    /// a re-emitted roster entry revived the record and restarted the grace.
    /// W01 exit, checked at every sampled tick: from the first tick that can
    /// see the dead process on no projection claims an exact live status, a
    /// live row carries the failed-probe mark 90 s after that tick, no record
    /// is live after the first established miss, the stale-since never moves,
    /// and both projections hide the row from 210 s and close it from 450 s
    /// after that tick, with scans continuing far past the end horizon.
    ///
    /// The real Codex and Qwen adapters drop the pid with the process and the
    /// entry 15 min after the last transcript write ("pid dropped", also for
    /// a session idle 11 min before its exit). The "kept" shapes go further
    /// than either adapter and keep the dead pid on the roster for the whole
    /// run. Of their phases, `modelCallInFlight` reaches the reducer only as
    /// a heartbeat, and neither adapter reports the permission and limit
    /// phases, so those two are synthetic. A removed and an
    /// unreadable roster, and a monitor that was down when the process exited,
    /// complete the sweep. Violations are collected over the whole sweep and
    /// asserted once: with one assertion per tick or per case, XCTest did not
    /// record every failing case, so a broken guard looked like a narrow one.
    func testPA01NoProcessDeathShapeKeepsABoundCodexOrQwenRowPastTheEndHorizon() async throws {
        let kept: (SessionKey, ObservationBasis, TurnPhase) -> ScanResult = { key, basis, phase in
            ScanResult(sessions: [self.observed(key, phase: phase, basis: basis)], rosterReadable: true)
        }
        // `dropAt` is when the transcript turns 15 min old: 900 s for a write
        // at t=0, 300 s for a last write at t=-600, 11 min before the exit at t=60.
        let pidDropped: (SessionKey, ObservationBasis, Int, TurnPhase, Int) -> ScanResult = {
            key, basis, t, phase, dropAt in
            ScanResult(
                sessions: t < dropAt ? [self.observed(key, phase: phase, basis: basis, holdsProcess: false)] : [],
                rosterReadable: true)
        }
        var cases: [(phase: TurnPhase, shape: DeathShape)] = []
        for phase in [TurnPhase.turnFinished, .modelCallInFlight, .awaitingUserPermission, .sessionLimitReached] {
            cases.append(
                (phase, DeathShape(name: "kept \(phase)", anchor: 60) { key, basis, _ in kept(key, basis, phase) }))
            cases.append(
                (
                    phase,
                    DeathShape(name: "kept \(phase), exited while down", anchor: 3_600, outage: 60..<3_600) {
                        key, basis, _ in kept(key, basis, phase)
                    }
                ))
        }
        for phase in [TurnPhase.turnFinished, .modelCallInFlight] {
            cases.append(
                (phase, DeathShape(name: "pid dropped \(phase)", anchor: 60) { pidDropped($0, $1, $2, phase, 900) }))
            cases.append(
                (
                    phase,
                    DeathShape(name: "pid dropped \(phase), idle before exit", anchor: 60) {
                        pidDropped($0, $1, $2, phase, 300)
                    }
                ))
            cases.append(
                (
                    phase,
                    DeathShape(name: "pid dropped \(phase), relaunched in reach", anchor: 600, outage: 60..<600) {
                        pidDropped($0, $1, $2, phase, 900)
                    }
                ))
        }
        cases.append(
            (
                .turnFinished,
                DeathShape(name: "removed", anchor: 60) { _, _, _ in
                    ScanResult(sessions: [], rosterReadable: true)
                }
            ))
        cases.append(
            (
                .turnFinished,
                DeathShape(name: "roster unreadable", anchor: 60) { _, _, _ in
                    ScanResult(sessions: [], rosterReadable: false)
                }
            ))
        cases.append(
            (
                .modelCallInFlight,
                DeathShape(name: "removed while down", anchor: 3_600, outage: 60..<3_600) { _, _, _ in
                    ScanResult(sessions: [], rosterReadable: true)
                }
            ))
        cases.append(
            (
                .modelCallInFlight,
                DeathShape(name: "unreadable while down", anchor: 3_600, outage: 60..<3_600) { _, _, _ in
                    ScanResult(sessions: [], rosterReadable: false)
                }
            ))
        XCTAssertEqual(cases.count, 18)

        var failures: [String] = []
        for provider in ["codex", "qwen-code"] {
            for scanFirst in [true, false] {
                for (phase, shape) in cases {
                    let context = "\(provider), scanFirst=\(scanFirst), \(shape.name)"
                    let duration = shape.anchor + 10_800
                    let records = await replayProcessDeath(
                        provider: provider, phase: phase, shape: shape, scanFirst: scanFirst,
                        duration: duration)
                    let markBy = shape.anchor + 90
                    let hideBy = shape.anchor + 210
                    let endBy = shape.anchor + 450
                    var violations: [String] = []
                    func check(_ holds: Bool, _ violation: @autoclosure () -> String) {
                        if !holds { violations.append(violation()) }
                    }
                    let shownAt = base.addingTimeInterval(30)
                    check(
                        records[30].map {
                            SessionSort.shouldPresent(SessionProjector.projectLegacy($0, now: shownAt), now: shownAt)
                        } == true,
                        "not shown while the process runs")
                    // One stale-since for the whole run, never a revival after it.
                    var missingSince: Set<Date> = []
                    var sawMissing = false
                    for (seconds, record) in records.sorted(by: { $0.key < $1.key }) {
                        let now = base.addingTimeInterval(Double(seconds))
                        let liveness = record.evidence.liveness
                        switch liveness.assessment {
                        case .staleSuspected(reason: .processMissing, let since):
                            missingSince.insert(since)
                            sawMissing = true
                        case .live:
                            check(!sawMissing, "live again at t=\(seconds)")
                            check(
                                seconds < markBy || liveness.processUnconfirmedSince != nil,
                                "live without the failed-probe mark at t=\(seconds)")
                        default:
                            break
                        }
                        for projected in [
                            SessionProjector.project(record, now: now),
                            SessionProjector.projectLegacy(record, now: now),
                        ] {
                            if seconds >= shape.anchor {
                                check(
                                    projected.lifecycle != .live || projected.confidence != .exact,
                                    "exact live at t=\(seconds)")
                            }
                            if seconds >= hideBy {
                                check(!SessionSort.shouldPresent(projected, now: now), "presented at t=\(seconds)")
                            }
                            if seconds >= endBy {
                                check(projected.lifecycle == .closed, "open at t=\(seconds)")
                            }
                        }
                    }
                    check(missingSince.count == 1, "stale-since moved: \(missingSince)")
                    for seconds in [hideBy, endBy, duration] {
                        check(records[seconds] != nil, "no record at t=\(seconds)")
                    }
                    if !violations.isEmpty {
                        failures.append("\(context): \(violations.count) violations, first \(violations.prefix(3))")
                    }
                }
            }
        }
        // One assertion for the whole sweep: with one per case, XCTest
        // recorded 14 of 16 failing cases in this async test.
        XCTAssertTrue(
            failures.isEmpty,
            "\(failures.count) of \(4 * cases.count) cases failed:\n" + failures.joined(separator: "\n"))
    }
}
