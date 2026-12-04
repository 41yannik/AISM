import XCTest
import DomainCore
import LifecycleKit
@testable import SessionSourceKit
import SessionStoreKit

/// B7 regression contract for records without process identity ("unbound").
///
/// Composes the real scanner, reducer, lifecycle driver and legacy projection
/// with the one observation shape only the roster-plus-locator sources can
/// emit: a session the roster lists but the file-holder locator refused to
/// bind (`pid == nil`). Such a record carries no process identity, so the
/// lifecycle driver never probes it. The end paths under test live entirely in
/// `LocalSourceScanner` and are documented in
/// `docs/architecture/b7-unbound-record-end-path.md`, section 4.0.
///
/// "unklar" is what the panel and menu bar show for
/// `lifecycle == .stale || confidence == .unknown`.
final class B7UnboundRecordEndPathTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private actor StateBox {
        var state = MonitorState.empty
        func apply(_ event: SessionEvent) { state = Reducer.reduce(state, event) }
        func read() -> MonitorState { state }
        func snapshots() -> [SessionSnapshot] { SessionSnapshotBuilder.snapshots(from: state) }
        /// The launch recovery mark `SessionStore` puts on the loaded state.
        /// Its purge of closed and expendable records is left out: neither
        /// applies to the one open record these replays keep.
        func restart(at date: Date) { state = Reducer.markingAllLiveStale(state, at: date) }
    }

    private struct DeadProbe: ProcessProbing {
        func isAlive(_ identity: ProcessIdentity) -> Bool { false }
    }

    private struct AliveProbe: ProcessProbing {
        func isAlive(_ identity: ProcessIdentity) -> Bool { true }
    }

    /// Alive until the replay flips it. The replay runs one scan and one
    /// tick at a time, so the flag is never read while it is written.
    private final class FlipProbe: ProcessProbing, @unchecked Sendable {
        var dead = false
        func isAlive(_ identity: ProcessIdentity) -> Bool { !dead }
    }

    private struct Replay {
        var records: [Int: SessionRecordV3]
        var ledgers: [Int: ObservationLedger]
        var scannerEvents: [SessionEvent]
    }

    private func unbound(
        _ key: SessionKey, phase: TurnPhase, basis: ObservationBasis,
        transcript: Bool, at offset: TimeInterval = 0
    ) -> ObservedSession {
        ObservedSession(
            key: key, pid: nil, processStartTimeMicros: nil,
            cwd: "/fixture/project", workspaceRoot: "/fixture/project", startedAt: base,
            phase: phase, phaseAt: base.addingTimeInterval(offset),
            transcriptAdvancedAt: transcript ? base.addingTimeInterval(offset) : nil,
            transcriptSize: transcript ? 100 : nil, basis: basis)
    }

    private func bound(_ key: SessionKey) -> ObservedSession {
        ObservedSession(
            key: key, pid: 4242, processStartTimeMicros: 100,
            cwd: "/fixture/project", workspaceRoot: "/fixture/project", startedAt: base,
            phase: .turnFinished, phaseAt: base,
            transcriptAdvancedAt: base, transcriptSize: 100, basis: .structural)
    }

    private func isUnclear(_ projected: EffectiveSession) -> Bool {
        projected.lifecycle == .stale || projected.confidence == .unknown
    }

    private func finished(_ key: SessionKey) -> ScanResult {
        ScanResult(
            sessions: [
                unbound(
                    key, phase: .turnFinished, basis: .structural,
                    transcript: true)
            ], rosterReadable: true)
    }

    private func working(_ key: SessionKey) -> ScanResult {
        ScanResult(
            sessions: [
                unbound(
                    key, phase: .toolRunning, basis: .structural,
                    transcript: true)
            ], rosterReadable: true)
    }

    /// Roster still lists the key, the kernel says its PID is gone (C1).
    private func kernelGone(_ key: SessionKey) -> ScanResult {
        ScanResult(sessions: [], rosterReadable: true, processGoneSessions: [key])
    }

    private let removed = ScanResult(sessions: [], rosterReadable: true)
    private let unreadable = ScanResult(sessions: [], rosterReadable: false)

    /// Drives scanner + driver on a shared 30 s grid for `duration` seconds.
    /// `hooks(seconds)` are relay events that arrive just before that tick's
    /// scan. `identifiedKeys` is derived from the store exactly as
    /// `ServerHost` derives it (records whose `identity.process` is set).
    /// `outage` is a window in which the monitor does not run: no scan, no
    /// tick, no record. At its upper bound the replay stands in for a
    /// relaunch: a new lifecycle driver, an empty ledger and the launch
    /// recovery mark on the stored state.
    private func replay(
        key: SessionKey, duration: Int, probe: any ProcessProbing = DeadProbe(),
        outage: Range<Int>? = nil,
        hooks: (Int) -> [SessionEvent] = { _ in [] },
        results: (Int) -> [(String, ScanResult)]
    ) async -> Replay {
        let box = StateBox()
        func newDriver() -> LifecycleDriver {
            LifecycleDriver(
                probe: probe,
                snapshot: { await box.snapshots() }, apply: { await box.apply($0) })
        }
        var driver = newDriver()
        var ledger = ObservationLedger.empty
        var replay = Replay(records: [:], ledgers: [:], scannerEvents: [])
        for seconds in stride(from: 0, through: duration, by: 30) {
            let now = base.addingTimeInterval(Double(seconds))
            if let outage, outage.contains(seconds) { continue }
            if seconds == outage?.upperBound {
                await box.restart(at: now)
                driver = newDriver()
                ledger = .empty
            }
            for hook in hooks(seconds) { await box.apply(hook) }
            let state = await box.read()
            let output = LocalSourceScanner.diff(
                previous: ledger,
                results: results(seconds),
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
            replay.scannerEvents += output.events
            for event in output.events { await box.apply(event) }
            await driver.tick(now: now)
            replay.records[seconds] = await box.read().sessions[key.storageKey]
            replay.ledgers[seconds] = ledger
        }
        return replay
    }

    private func record(_ replay: Replay, _ seconds: Int) throws -> SessionRecordV3 {
        try XCTUnwrap(replay.records[seconds], "t=\(seconds)")
    }

    private func presented(_ replay: Replay, _ seconds: Int) throws -> Bool {
        let now = base.addingTimeInterval(Double(seconds))
        return SessionSort.shouldPresent(
            SessionProjector.projectLegacy(try record(replay, seconds), now: now), now: now)
    }

    private func neverEnded(_ replay: Replay, file: StaticString = #filePath, line: UInt = #line) {
        for (seconds, record) in replay.records.sorted(by: { $0.key < $1.key }) {
            if case .ended = record.evidence.liveness.assessment {
                XCTFail("t=\(seconds): unexpected end", file: file, line: line)
            }
        }
    }

    private func kinds(_ replay: Replay) -> [EventKind] { replay.scannerEvents.map(\.kind) }

    // MARK: T1, kernel leg of an authoritative roster

    /// Grok still lists the session, the kernel says its PID is gone from
    /// t=60: processMissing after the 60 s grace, hidden at 90 s as before,
    /// state end 5 min after the missing mark, stamped with the missing time.
    func testT1KernelGoneUnboundGrokRecordEndsFiveMinutesAfterProcessMissing() async throws {
        let key = SessionKey(provider: "grok", providerSessionID: "b7-kernel-gone")
        let replay = await replay(key: key, duration: 14_550) { seconds in
            [("grok", seconds < 60 ? finished(key) : kernelGone(key))]
        }
        let missingAt = base.addingTimeInterval(120)
        XCTAssertEqual(try record(replay, 90).evidence.liveness.assessment, .live)
        XCTAssertEqual(
            try record(replay, 120).evidence.liveness.assessment,
            .staleSuspected(reason: .processMissing, since: missingAt))
        XCTAssertTrue(try presented(replay, 120))
        XCTAssertFalse(try presented(replay, 210), "90 s process-missing hide, unchanged")
        XCTAssertEqual(
            try record(replay, 390).evidence.liveness.assessment,
            .staleSuspected(reason: .processMissing, since: missingAt))
        XCTAssertEqual(
            try record(replay, 420).evidence.liveness.assessment,
            .ended(reason: .reconciliation, at: missingAt),
            "the end is stamped with the processMissing instant (C2)")
        XCTAssertEqual(try record(replay, 420).evidence.metadata.closedAt, missingAt)
        XCTAssertEqual(
            SessionProjector.projectLegacy(
                try record(replay, 420),
                now: base.addingTimeInterval(420)
            ).lifecycle, .closed)
        XCTAssertFalse(try presented(replay, 420))
        XCTAssertEqual(
            try record(replay, 14_550).evidence.liveness.assessment,
            .ended(reason: .reconciliation, at: missingAt), "never resurrected, purge is separate")

        let ends = replay.scannerEvents.filter { $0.kind == .endedByReconciliation }
        XCTAssertEqual(ends.count, 1)
        XCTAssertEqual(ends.first?.source, .localStore)
        XCTAssertEqual(ends.first?.observedAt, missingAt)
        XCTAssertEqual(
            ends.first?.eventID,
            "local:\(key.storageKey):kernelGone:\(Int64(missingAt.timeIntervalSince1970 * 1000))")
        XCTAssertNil(
            try XCTUnwrap(replay.ledgers[420]).pendingKernelEnds[key.storageKey],
            "bookkeeping is deleted on emission (C3)")
    }

    /// T1b: the key reappears on the roster before the pending end fires.
    func testT1bReappearanceBeforeTheEndRevivesAndClearsThePendingEnd() async throws {
        let key = SessionKey(provider: "grok", providerSessionID: "b7-kernel-gone-back")
        let replay = await replay(key: key, duration: 900) { seconds in
            switch seconds {
            case ..<60: return [("grok", finished(key))]
            case ..<300: return [("grok", kernelGone(key))]
            default:
                return [
                    (
                        "grok",
                        ScanResult(
                            sessions: [
                                unbound(
                                    key, phase: .turnFinished,
                                    basis: .structural, transcript: true, at: Double(seconds))
                            ], rosterReadable: true)
                    )
                ]
            }
        }
        XCTAssertNotNil(try XCTUnwrap(replay.ledgers[270]).pendingKernelEnds[key.storageKey])
        XCTAssertEqual(try record(replay, 300).evidence.liveness.assessment, .live)
        XCTAssertTrue(try XCTUnwrap(replay.ledgers[300]).pendingKernelEnds.isEmpty)
        XCTAssertEqual(try record(replay, 900).evidence.liveness.assessment, .live)
        neverEnded(replay)
        XCTAssertFalse(kinds(replay).contains(.endedByReconciliation))
    }

    /// F1: a hook without identity revives the record between the missing mark
    /// (t=120) and the owed end (t=420). The end is stamped with the missing
    /// instant, so the reducer's ordering guard drops it: the record stays
    /// live and presented as the hook left it. F2: the dropped end still
    /// writes `metadata.closedAt` and an `.ended` localStore liveness-ledger
    /// entry (pre-existing reducer behaviour, no UI consumer); pinned here so
    /// the side effect stays visible.
    func testF1HookRevivalBetweenMissingAndEndDropsTheBackdatedEnd() async throws {
        let key = SessionKey(provider: "grok", providerSessionID: "b7-hook-revival")
        let hookAt = base.addingTimeInterval(300)
        let replay = await replay(
            key: key, duration: 900,
            hooks: { seconds in
                guard seconds == 300 else { return [] }
                return [
                    SessionEvent(
                        eventID: "hook-stop", schemaVersion: 1, source: .hook,
                        observedAt: hookAt, receivedAt: hookAt,
                        observation: SessionObservation(key: key), kind: .stop(windowFocused: true))
                ]
            },
            results: { seconds in
                [("grok", seconds < 60 ? finished(key) : kernelGone(key))]
            })
        let missingAt = base.addingTimeInterval(120)
        XCTAssertEqual(
            try record(replay, 270).evidence.liveness.assessment,
            .staleSuspected(reason: .processMissing, since: missingAt))
        XCTAssertEqual(try record(replay, 300).evidence.liveness.assessment, .live)
        XCTAssertEqual(try record(replay, 300).evidence.providerStatus?.activity, .turnFinished)
        XCTAssertEqual(try record(replay, 300).evidence.providerStatus?.source, .hook)
        XCTAssertNil(try record(replay, 300).identity.process, "the hook carried no identity")
        XCTAssertNotNil(
            try XCTUnwrap(replay.ledgers[390]).pendingKernelEnds[key.storageKey],
            "the scanner cannot see the hook; the owed end is still pending")

        let ends = replay.scannerEvents.filter { $0.kind == .endedByReconciliation }
        XCTAssertEqual(ends.count, 1)
        XCTAssertEqual(ends.first?.observedAt, missingAt, "backdated to the missing instant (C2)")
        XCTAssertEqual(
            try record(replay, 420).evidence.liveness.assessment, .live,
            "older than the hook's liveness evidence: dropped by the reducer")
        XCTAssertEqual(try record(replay, 420).evidence.liveness.observedAt, hookAt)
        XCTAssertTrue(try presented(replay, 420))
        XCTAssertEqual(try record(replay, 900).evidence.liveness.assessment, .live)
        neverEnded(replay)
        XCTAssertTrue(try XCTUnwrap(replay.ledgers[420]).pendingKernelEnds.isEmpty, "emitted once, dropped (C3)")

        // F2: pre-existing reducer side effect of a dropped end.
        XCTAssertEqual(
            try record(replay, 420).evidence.metadata.closedAt, missingAt,
            "Reducer.swift:642 writes closedAt even when writeLiveness dropped the end")
        let ledgerEntry = try record(replay, 420)
            .evidence.livenessLedger[EventSource.localStore.defaultSensorID.storageKey]
        XCTAssertEqual(
            ledgerEntry?.assessment, .ended(reason: .reconciliation, at: missingAt),
            "the per-sensor ledger records the dropped claim; the effective assessment does not")
        XCTAssertEqual(
            SessionProjector.projectLegacy(
                try record(replay, 420),
                now: base.addingTimeInterval(420)
            ).lifecycle, .live,
            "closedAt alone never projects as closed")
    }

    /// T1c: an entry Grok REMOVED from its roster carries no kernel evidence;
    /// roster-removal semantics are unmeasured (R5), so the 4 h clock stays.
    func testT1cRosterRemovedUnboundGrokRecordKeepsTheFourHourClock() async throws {
        let key = SessionKey(provider: "grok", providerSessionID: "b7-roster-removed")
        let replay = await replay(key: key, duration: 14_550) { seconds in
            [("grok", seconds < 60 ? finished(key) : removed)]
        }
        let missingAt = base.addingTimeInterval(120)
        XCTAssertEqual(
            try record(replay, 120).evidence.liveness.assessment,
            .staleSuspected(reason: .processMissing, since: missingAt))
        XCTAssertFalse(try presented(replay, 210))
        XCTAssertEqual(
            try record(replay, 14_400).evidence.liveness.assessment,
            .staleSuspected(reason: .processMissing, since: missingAt),
            "no identity, no kernel evidence: the 5 min reconciliation end does not apply")
        if case .ended(reason: .reconciliation, _) = try record(replay, 14_550).evidence.liveness.assessment {
        } else {
            XCTFail("unbound stale record ends after the 4 h unverifiable clock")
        }
        XCTAssertFalse(
            kinds(replay).contains(.endedByReconciliation),
            "the scanner emits no end without kernel evidence")
        XCTAssertTrue(replay.ledgers.values.allSatisfy { $0.pendingKernelEnds.isEmpty })
    }

    /// T1c2: a recency-indexed provider never reports kernel evidence; the
    /// same replay for Codex is byte-for-byte today's behaviour.
    func testT1cRecencyProviderUnboundRecordKeepsTheFourHourClock() async throws {
        let key = SessionKey(provider: "codex", providerSessionID: "b7-codex-unbound")
        let replay = await replay(key: key, duration: 14_550) { seconds in
            [("codex", seconds < 60 ? finished(key) : removed)]
        }
        XCTAssertEqual(
            try record(replay, 420).evidence.liveness.assessment,
            .staleSuspected(reason: .processMissing, since: base.addingTimeInterval(120)))
        if case .ended(reason: .reconciliation, _) = try record(replay, 14_550).evidence.liveness.assessment {
        } else {
            XCTFail("unbound stale record ends after the 4 h unverifiable clock")
        }
        XCTAssertFalse(kinds(replay).contains(.endedByReconciliation))
    }

    /// T1d: a bound record keeps probe arbitration. Dead probe: identical to
    /// RF-01 (hidden at 180, closed at 420). Alive probe: stays live.
    func testT1dBoundGrokRecordIsArbitratedByTheProbeNotTheScanner() async throws {
        let key = SessionKey(provider: "grok", providerSessionID: "b7-bound")
        let dead = await replay(key: key, duration: 450) { seconds in
            [
                (
                    "grok",
                    seconds == 0
                        ? ScanResult(sessions: [bound(key)], rosterReadable: true) : kernelGone(key)
                )
            ]
        }
        XCTAssertEqual(try record(dead, 60).evidence.liveness.assessment, .live)
        XCTAssertFalse(try presented(dead, 180))
        XCTAssertEqual(
            SessionProjector.projectLegacy(
                try record(dead, 420),
                now: base.addingTimeInterval(420)
            ).lifecycle, .closed)
        XCTAssertFalse(
            kinds(dead).contains(.endedByReconciliation),
            "the scanner never ends a bound record")
        XCTAssertTrue(dead.ledgers.values.allSatisfy { $0.pendingKernelEnds.isEmpty })

        let alive = await replay(key: key, duration: 900, probe: AliveProbe()) { seconds in
            [
                (
                    "grok",
                    seconds == 0
                        ? ScanResult(sessions: [bound(key)], rosterReadable: true) : kernelGone(key)
                )
            ]
        }
        XCTAssertEqual(try record(alive, 900).evidence.liveness.assessment, .live)
        neverEnded(alive)
        XCTAssertTrue(alive.ledgers.values.allSatisfy { $0.pendingKernelEnds.isEmpty })
    }

    // MARK: T2, unreadable authoritative roster

    /// Grok's roster becomes unreadable at t=60 and stays so: the unbound
    /// record is marked stale(recovery) once the 60 s grace passed, stamped
    /// with the first unreadable instant (E3); the existing 30 min hide and
    /// 4 h end clocks then run from that stamp.
    func testT2UnreadableGrokRosterMarksUnboundRecordStaleThenHidesAndEnds() async throws {
        let key = SessionKey(provider: "grok", providerSessionID: "b7-unreadable")
        let replay = await replay(key: key, duration: 14_490) { seconds in
            [("grok", seconds < 60 ? finished(key) : unreadable)]
        }
        let unreadableSince = base.addingTimeInterval(60)
        XCTAssertEqual(try record(replay, 90).evidence.liveness.assessment, .live)
        XCTAssertEqual(
            try record(replay, 120).evidence.liveness.assessment,
            .staleSuspected(reason: .recovery, since: unreadableSince))
        let marked = SessionProjector.projectLegacy(try record(replay, 120), now: base.addingTimeInterval(120))
        XCTAssertTrue(isUnclear(marked))
        XCTAssertEqual(marked.staleReason, .recovery)
        XCTAssertTrue(try presented(replay, 120))
        XCTAssertTrue(try presented(replay, 1_830))
        XCTAssertFalse(try presented(replay, 1_860), "30 min from the unreadable stamp")
        XCTAssertEqual(
            try record(replay, 14_460).evidence.liveness.assessment,
            .staleSuspected(reason: .recovery, since: unreadableSince))
        XCTAssertEqual(
            try record(replay, 14_490).evidence.liveness.assessment,
            .ended(reason: .reconciliation, at: base.addingTimeInterval(14_490)))
        XCTAssertEqual(
            SessionProjector.projectLegacy(
                try record(replay, 14_490),
                now: base.addingTimeInterval(14_490)
            ).lifecycle, .closed)

        let marks = replay.scannerEvents.filter {
            if case .markStale = $0.kind { return true } else { return false }
        }
        XCTAssertEqual(marks.count, 1, "once, tracked in the ledger")
        XCTAssertEqual(marks.first?.kind, .markStale(reason: "recovery"))
        XCTAssertEqual(marks.first?.observedAt, unreadableSince)
        XCTAssertEqual(
            try XCTUnwrap(replay.ledgers[120]).entries[key.storageKey]?.rosterUnreadableStaleAt,
            unreadableSince)
        XCTAssertEqual(try XCTUnwrap(replay.ledgers[120]).unreadableSince["grok"], unreadableSince)
    }

    /// T2b: the roster becomes readable again and still lists the key.
    func testT2bReadableRosterListingTheKeyRevivesTheStaleRecord() async throws {
        let key = SessionKey(provider: "grok", providerSessionID: "b7-unreadable-back")
        let replay = await replay(key: key, duration: 900) { seconds in
            switch seconds {
            case ..<60: return [("grok", finished(key))]
            case ..<600: return [("grok", unreadable)]
            default: return [("grok", finished(key))]
            }
        }
        XCTAssertEqual(
            try record(replay, 570).evidence.liveness.assessment,
            .staleSuspected(reason: .recovery, since: base.addingTimeInterval(60)))
        XCTAssertEqual(try record(replay, 600).evidence.liveness.assessment, .live)
        XCTAssertEqual(
            SessionProjector.projectLegacy(
                try record(replay, 600),
                now: base.addingTimeInterval(600)
            ).lifecycle, .live)
        XCTAssertNil(try XCTUnwrap(replay.ledgers[600]).entries[key.storageKey]?.rosterUnreadableStaleAt)
        XCTAssertTrue(try XCTUnwrap(replay.ledgers[600]).unreadableSince.isEmpty)
        neverEnded(replay)
    }

    /// T2c: the roster becomes readable again, still lists the key, and the
    /// kernel says the PID is gone: the readable path and the kernel end take over.
    func testT2cReadableRosterWithDeadPIDHandsOverToTheKernelEnd() async throws {
        let key = SessionKey(provider: "grok", providerSessionID: "b7-unreadable-then-dead")
        let replay = await replay(key: key, duration: 990) { seconds in
            switch seconds {
            case ..<60: return [("grok", finished(key))]
            case ..<600: return [("grok", unreadable)]
            default: return [("grok", kernelGone(key))]
            }
        }
        let missingAt = base.addingTimeInterval(660)
        XCTAssertEqual(
            try record(replay, 660).evidence.liveness.assessment,
            .staleSuspected(reason: .processMissing, since: missingAt))
        XCTAssertEqual(
            try record(replay, 930).evidence.liveness.assessment,
            .staleSuspected(reason: .processMissing, since: missingAt))
        XCTAssertEqual(
            try record(replay, 960).evidence.liveness.assessment,
            .ended(reason: .reconciliation, at: missingAt))
    }

    /// T2d: a bound record under an unreadable roster is untouched by the
    /// scanner; RF-01's three-hour contract holds unchanged.
    func testT2dBoundGrokRecordUnderUnreadableRosterIsUntouched() async throws {
        let key = SessionKey(provider: "grok", providerSessionID: "b7-bound-unreadable")
        let replay = await replay(key: key, duration: 10_800, probe: AliveProbe()) { seconds in
            [
                (
                    "grok",
                    seconds == 0
                        ? ScanResult(sessions: [bound(key)], rosterReadable: true) : unreadable
                )
            ]
        }
        let record = try record(replay, 10_800)
        XCTAssertEqual(
            record.evidence.liveness.assessment, .live,
            "missing file/window evidence alone is not a process-end verdict")
        let projected = SessionProjector.projectLegacy(record, now: base.addingTimeInterval(10_800))
        XCTAssertNotEqual(projected.confidence, .exact)
        XCTAssertEqual(projected.lifecycle, .stale)
        XCTAssertFalse(try presented(replay, 10_800))
        XCTAssertFalse(kinds(replay).contains { if case .markStale = $0 { return true } else { return false } })
        XCTAssertTrue(replay.ledgers.values.allSatisfy { $0.pendingKernelEnds.isEmpty })
    }

    /// T2e: bound at t=0, locator dropout at t=30 (unbound observation, the
    /// store keeps the identity: sparse metadata never erases a binding), then
    /// the roster goes dark. The store identity, derived like `ServerHost`
    /// derives it, keeps both unbound paths away; the probe arbitrates.
    func testT2eStoreIdentifiedRecordIsNeverMarkedByTheUnreadableRoster() async throws {
        let key = SessionKey(provider: "grok", providerSessionID: "b7-identified")
        let replay = await replay(key: key, duration: 900, probe: AliveProbe()) { seconds in
            switch seconds {
            case 0: return [("grok", ScanResult(sessions: [bound(key)], rosterReadable: true))]
            case 30: return [("grok", finished(key))]
            default: return [("grok", unreadable)]
            }
        }
        XCTAssertEqual(
            try record(replay, 30).identity.process, ProcessIdentity(pid: 4242, startTimeMicros: 100),
            "the store keeps the binding through the locator dropout")
        XCTAssertNil(
            try XCTUnwrap(replay.ledgers[30]).entries[key.storageKey]?.processIdentity,
            "the ledger entry itself is unbound after the dropout")
        XCTAssertEqual(try record(replay, 900).evidence.liveness.assessment, .live)
        XCTAssertFalse(kinds(replay).contains { if case .markStale = $0 { return true } else { return false } })
        XCTAssertFalse(kinds(replay).contains(.endedByReconciliation))
        neverEnded(replay)
    }

    /// T2f: providers without any ledger entry (hook-only, declared
    /// unverified) report an unreadable roster forever and must emit nothing.
    func testT2fUnreadableRosterOfAProviderWithoutEntriesEmitsNothing() async throws {
        let key = SessionKey(provider: "gemini-cli", providerSessionID: "none")
        let replay = await replay(key: key, duration: 600) { _ in [("gemini-cli", unreadable)] }
        XCTAssertTrue(replay.scannerEvents.isEmpty)
        XCTAssertNil(replay.records[600])
    }

    // MARK: T3, listed with a living PID, unbound, no turn edge

    /// Rule 1 behaviour, pinned: the process exists and ownership is unproven,
    /// so the row is "unklar" and later hidden but never ended while listed.
    /// Once the kernel reports the PID gone, the kernel end applies.
    func testT3ListedUnboundRosterOnlyEntryStaysLiveUntilTheKernelSaysGone() async throws {
        let key = SessionKey(provider: "grok", providerSessionID: "b7-roster-only")
        let listed = ScanResult(
            sessions: [
                unbound(
                    key, phase: .indeterminate, basis: .rosterOnly,
                    transcript: false)
            ], rosterReadable: true)
        let replay = await replay(key: key, duration: 11_190) { seconds in
            [("grok", seconds <= 10_800 ? listed : kernelGone(key))]
        }
        for seconds in stride(from: 0, through: 10_800, by: 30) {
            XCTAssertEqual(try record(replay, seconds).evidence.liveness.assessment, .live, "t=\(seconds)")
        }
        let decayed = SessionProjector.projectLegacy(try record(replay, 300), now: base.addingTimeInterval(300))
        XCTAssertEqual(decayed.activity, .unknown)
        XCTAssertTrue(isUnclear(decayed))
        XCTAssertTrue(try presented(replay, 300))
        XCTAssertFalse(try presented(replay, 1_830))

        let missingAt = base.addingTimeInterval(10_890)
        XCTAssertEqual(
            try record(replay, 10_890).evidence.liveness.assessment,
            .staleSuspected(reason: .processMissing, since: missingAt))
        XCTAssertEqual(
            try record(replay, 11_190).evidence.liveness.assessment,
            .ended(reason: .reconciliation, at: missingAt))
    }

    // MARK: T4, terminal-close sweep (T-009)

    private struct CloseShape {
        var name: String
        /// When the monitor can first know the terminal is gone.
        var anchor: Int
        var probe: any ProcessProbing = DeadProbe()
        /// Seconds after `anchor` from which the row must stay hidden.
        var hiddenAfter = 1_830
        /// A step at which the record must still be live, if the shape
        /// models a process that is alive until the close.
        var liveAt: Int?
        var outage: Range<Int>?
        var start: (SessionKey) -> ScanResult
        var after: (SessionKey) -> ScanResult
    }

    /// The 2026-08-22 incident: a Grok row stayed "unklar" for about 3 h after
    /// its terminal closed. Every close shape the scanner and driver can see,
    /// including a monitor that was not running when the terminal closed, must
    /// hide the row from 30 min after the anchor plus one scan, and keep it
    /// hidden for the rest of a 3 h window. A bound row whose process dies
    /// with the terminal is held to the process-missing hide instead.
    func testT4NoTerminalCloseShapeKeepsAGrokRowPresentedPastThirtyMinutes() async throws {
        let boundProbe = FlipProbe()
        let shapes = [
            CloseShape(name: "kernel gone", anchor: 60, start: finished, after: kernelGone),
            CloseShape(
                name: "removed, generation gone", anchor: 60, start: finished,
                after: { ScanResult(sessions: [], rosterReadable: true, removedProcessGoneSessions: [$0]) }),
            CloseShape(name: "removed, no kernel evidence", anchor: 60, start: finished, after: { _ in self.removed }),
            CloseShape(name: "roster unreadable", anchor: 60, start: finished, after: { _ in self.unreadable }),
            // A row that was still working when the monitor went down, so
            // the finished-row hide cannot mask a missing recovery mark.
            CloseShape(
                name: "closed while the monitor was down", anchor: 7_200, outage: 60..<7_200,
                start: working, after: { _ in self.removed }),
            CloseShape(
                name: "closed while down, kernel gone", anchor: 7_200, outage: 60..<7_200,
                start: working, after: kernelGone),
            // processMissingToStale (60 s, strict >, so the 30 s grid first
            // exceeds it at 90 s) plus processMissingHideAfter (90 s).
            CloseShape(
                name: "bound, removed", anchor: 60, probe: boundProbe, hiddenAfter: 180, liveAt: 90,
                start: { ScanResult(sessions: [self.bound($0)], rosterReadable: true) },
                after: { _ in self.removed }),
        ]
        for shape in shapes {
            let key = SessionKey(provider: "grok", providerSessionID: "b7-sweep")
            let replay = await replay(key: key, duration: 11_400, probe: shape.probe, outage: shape.outage) {
                boundProbe.dead = $0 >= 60
                return [("grok", $0 < 60 ? shape.start(key) : shape.after(key))]
            }
            XCTAssertTrue(try presented(replay, 30), "\(shape.name): shown before the close")
            if let liveAt = shape.liveAt {
                XCTAssertEqual(
                    try record(replay, liveAt).evidence.liveness.assessment, .live,
                    "\(shape.name): alive until the close")
            }
            if shape.outage != nil {
                XCTAssertEqual(
                    try record(replay, shape.anchor).evidence.liveness.assessment,
                    .staleSuspected(reason: .recovery, since: base.addingTimeInterval(Double(shape.anchor))),
                    "\(shape.name): recovery mark at the relaunch")
                XCTAssertTrue(try presented(replay, shape.anchor), "\(shape.name): shown at the relaunch")
            }
            // unverifiableStaleHideAfter (30 min) plus one 30 s scan, or the
            // shape's own tighter bound.
            let deadline = shape.anchor + shape.hiddenAfter
            XCTAssertNotNil(replay.records[deadline], "\(shape.name): record kept at t=\(deadline)")
            for seconds in replay.records.keys.sorted() where seconds >= deadline {
                XCTAssertFalse(try presented(replay, seconds), "\(shape.name): still presented at t=\(seconds)")
            }
            XCTAssertFalse(try presented(replay, 10_800), "\(shape.name): presented 3 h after the close")
        }
    }
}
