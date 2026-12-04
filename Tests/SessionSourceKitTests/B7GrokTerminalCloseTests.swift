import XCTest
import DomainCore
@testable import SessionSourceKit

/// B7 removed-entry leg, replayed through the real Grok adapter.
///
/// Event shape of a real Grok terminal close (live report 2026-09-14): the
/// Grok process exits and Grok removes its entry from `active_sessions.json`
/// in the same moment. Before this leg existed, an UNBOUND record (the
/// file-holder locator never proved ownership) saw only "removed" and stayed
/// `staleSuspected(processMissing)`, i.e. "unklar", for the 4 h unverifiable
/// clock. Fixture data is synthetic: fixed ids, no titles, no personal paths.
final class B7GrokTerminalCloseTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/fixture/home")
    private let cwd = "/fixture/project"
    private let sessionID = "b7-terminal-close"
    private let pid: Int32 = 4242
    private let start: Int64 = 1_000_000
    private let base = ISO8601DateFormatter().date(from: "2026-08-03T10:00:00Z")!

    /// Kernel view the test changes between scans.
    private final class Kernel: ProcessStartTimeProviding, @unchecked Sendable {
        private let lock = NSLock()
        private var table: [Int32: Int64] = [:]
        func set(_ pid: Int32, _ start: Int64?) {
            lock.lock()
            table[pid] = start
            lock.unlock()
        }
        func startTimeMicros(of pid: Int32) -> Int64? {
            lock.lock()
            defer { lock.unlock() }
            return table[pid]
        }
    }

    private struct Replay {
        var records: [Int: SessionRecordV3] = [:]
        var events: [SessionEvent] = []
    }

    private var key: SessionKey { SessionKey(provider: "grok", providerSessionID: sessionID) }

    /// 30 s grid. The session is listed and running until `closeAt`; from then
    /// on the roster is empty and `afterClose` decides what the kernel runs
    /// under the old PID. The locator never binds, so the record is unbound.
    private func replay(
        closeAt: Int, duration: Int, afterClose: Int64?, deathAt: Int? = nil
    ) -> Replay {
        let fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".grok"))
        let roster = home.appendingPathComponent(".grok/active_sessions.json")
        fs.addFile(
            GrokLocalSource.eventsURL(home: home, cwd: cwd, sessionID: sessionID),
            Data(#"{"ts":"2026-08-03T10:00:00.000Z","type":"turn_ended"}"#.utf8 + [0x0A]),
            modifiedAt: base)
        let kernel = Kernel()
        let source = GrokLocalSource(
            home: home, fileSystem: fs.system, processStartTime: kernel,
            processAncestry: FakeProcessAncestry(trees: [:]),
            processLocator: FakeRosterProcessLocator(startTimes: [:]))
        var state = MonitorState.empty
        var ledger = ObservationLedger.empty
        var replay = Replay()
        for seconds in stride(from: 0, through: duration, by: 30) {
            let now = base.addingTimeInterval(Double(seconds))
            if seconds < closeAt {
                fs.addFile(roster, json: [["session_id": sessionID, "pid": pid, "cwd": cwd]])
                kernel.set(pid, start)
            } else {
                fs.addFile(roster, json: [[String: Any]]())
                kernel.set(pid, deathAt.map { seconds >= $0 } == true ? nil : afterClose)
            }
            let output = LocalSourceScanner.diff(
                previous: ledger,
                results: [("grok", source.scan(now: now))],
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
            replay.events += output.events
            for event in output.events { state = Reducer.reduce(state, event) }
            replay.records[seconds] = state.sessions[key.storageKey]
        }
        return replay
    }

    private func assessment(_ replay: Replay, _ seconds: Int) throws -> LivenessAssessment {
        try XCTUnwrap(replay.records[seconds], "t=\(seconds)").evidence.liveness.assessment
    }

    /// The real shape: process and roster entry vanish together. The record
    /// ends 5 min after its processMissing mark, like a listed entry with a
    /// dead PID (C1) and like a bound record after a failed probe.
    func testClosedTerminalEndsTheUnboundGrokRecordAfterTheKernelGrace() throws {
        let replay = replay(closeAt: 600, duration: 1_200, afterClose: nil)
        let missingAt = base.addingTimeInterval(660)
        XCTAssertNil(try XCTUnwrap(replay.records[570]).identity.process, "fixture must stay unbound")
        XCTAssertEqual(try assessment(replay, 570), .live)
        XCTAssertEqual(
            try assessment(replay, 660), .staleSuspected(reason: .processMissing, since: missingAt))
        XCTAssertEqual(
            try assessment(replay, 930), .staleSuspected(reason: .processMissing, since: missingAt))
        XCTAssertEqual(
            try assessment(replay, 960), .ended(reason: .reconciliation, at: missingAt),
            "a demonstrably gone process must not leave the record unklar for 4 h")
        let record = try XCTUnwrap(replay.records[960])
        let projected = SessionProjector.projectLegacy(record, now: base.addingTimeInterval(960))
        XCTAssertEqual(projected.lifecycle, .closed)
        XCTAssertFalse(SessionSort.shouldPresent(projected, now: base.addingTimeInterval(960)))
        XCTAssertEqual(replay.events.filter { $0.kind == .endedByReconciliation }.count, 1)
    }

    /// PID reuse: the old PID answers, but with a different kernel start time.
    /// The generation the roster attributed to the session is gone.
    func testRemovedEntryWhosePIDWasReusedStillEnds() throws {
        let replay = replay(closeAt: 600, duration: 1_200, afterClose: start + 5)
        XCTAssertEqual(
            try assessment(replay, 960),
            .ended(reason: .reconciliation, at: base.addingTimeInterval(660)))
    }

    /// `/new`, `/resume` or a concurrent writer: Grok drops the entry while the
    /// same process keeps running. No kernel evidence, so the record keeps the
    /// 4 h unverifiable clock (C1 unchanged for this case).
    func testRemovedEntryWhoseProcessStillRunsKeepsTheFourHourClock() throws {
        let replay = replay(closeAt: 600, duration: 1_800, afterClose: start)
        XCTAssertEqual(
            try assessment(replay, 1_800),
            .staleSuspected(reason: .processMissing, since: base.addingTimeInterval(660)))
        XCTAssertFalse(replay.events.contains { $0.kind == .endedByReconciliation })
    }

    /// Review finding (Codex, W3): removal while the process still runs, the
    /// processMissing mark goes out without kernel evidence at 660, and the
    /// process exits at 690. The late kernel evidence must still start the
    /// 5 min end (counted from 690), stamped at the mark.
    func testProcessDeathAfterTheMarkStillStartsTheKernelEnd() throws {
        let replay = replay(closeAt: 600, duration: 1_200, afterClose: start, deathAt: 690)
        let missingAt = base.addingTimeInterval(660)
        XCTAssertEqual(
            try assessment(replay, 960), .staleSuspected(reason: .processMissing, since: missingAt),
            "the grace runs from the kernel evidence, not from the mark")
        XCTAssertEqual(try assessment(replay, 990), .ended(reason: .reconciliation, at: missingAt))
        XCTAssertEqual(replay.events.filter { $0.kind == .endedByReconciliation }.count, 1)
    }

    /// A death past the late-evidence window is no longer attributed: the
    /// record keeps the 4 h clock.
    func testProcessDeathPastTheWindowKeepsTheFourHourClock() throws {
        let replay = replay(closeAt: 600, duration: 1_800, afterClose: start, deathAt: 1_290)
        XCTAssertEqual(
            try assessment(replay, 1_800),
            .staleSuspected(reason: .processMissing, since: base.addingTimeInterval(660)))
        XCTAssertFalse(replay.events.contains { $0.kind == .endedByReconciliation })
    }

    // MARK: Adapter contract of the removed-entry leg

    private func adapter(_ fs: FakeFileSystem, _ kernel: Kernel) -> GrokLocalSource {
        GrokLocalSource(
            home: home, fileSystem: fs.system, processStartTime: kernel,
            processAncestry: FakeProcessAncestry(trees: [:]),
            processLocator: FakeRosterProcessLocator(startTimes: [:]))
    }

    private func rosterURL() -> URL { home.appendingPathComponent(".grok/active_sessions.json") }

    private func listed(_ fs: FakeFileSystem) {
        fs.addFile(rosterURL(), json: [["session_id": sessionID, "pid": pid, "cwd": cwd]])
    }

    /// Removal is reported only once the recorded generation is gone, and a
    /// re-listed entry is no longer removed.
    func testRemovedEntryIsReportedOnlyWhileItsRecordedGenerationIsGone() {
        let fs = FakeFileSystem()
        let kernel = Kernel()
        let source = adapter(fs, kernel)
        kernel.set(pid, start)
        listed(fs)
        XCTAssertTrue(source.scan(now: base).removedProcessGoneSessions.isEmpty)
        fs.addFile(rosterURL(), json: [[String: Any]]())
        XCTAssertTrue(
            source.scan(now: base.addingTimeInterval(1)).removedProcessGoneSessions.isEmpty,
            "removed while the same generation runs: no kernel evidence")
        kernel.set(pid, nil)
        let gone = source.scan(now: base.addingTimeInterval(2))
        XCTAssertEqual(gone.removedProcessGoneSessions, [key])
        XCTAssertTrue(gone.processGoneSessions.isEmpty, "the listed-entry leg stays separate")
        kernel.set(pid, start + 7)
        listed(fs)
        XCTAssertTrue(source.scan(now: base.addingTimeInterval(3)).removedProcessGoneSessions.isEmpty)
    }

    /// The memory is bookkeeping, not a clock: past its retention a removed
    /// entry is forgotten, which withdraws the kernel evidence (4 h fallback).
    func testRemovedEntryIsForgottenAfterTheRetention() {
        let fs = FakeFileSystem()
        let kernel = Kernel()
        let source = adapter(fs, kernel)
        kernel.set(pid, start)
        listed(fs)
        _ = source.scan(now: base)
        fs.addFile(rosterURL(), json: [[String: Any]]())
        kernel.set(pid, nil)
        XCTAssertEqual(source.scan(now: base.addingTimeInterval(30)).removedProcessGoneSessions, [key])
        let late = base.addingTimeInterval(GrokRosterProcessMemory.retention + 1)
        XCTAssertTrue(source.scan(now: late).removedProcessGoneSessions.isEmpty)
        XCTAssertTrue(source.scan(now: late.addingTimeInterval(1)).removedProcessGoneSessions.isEmpty)
    }

    /// An unreadable roster says nothing about removal and keeps the memory.
    func testUnreadableRosterReportsNoRemovalAndKeepsTheMemory() {
        let fs = FakeFileSystem()
        let kernel = Kernel()
        let source = adapter(fs, kernel)
        kernel.set(pid, start)
        listed(fs)
        _ = source.scan(now: base)
        kernel.set(pid, nil)
        fs.addFile(rosterURL(), Data("{not-json".utf8))
        let dark = source.scan(now: base.addingTimeInterval(1))
        XCTAssertFalse(dark.rosterReadable)
        XCTAssertTrue(dark.removedProcessGoneSessions.isEmpty)
        fs.addFile(rosterURL(), json: [[String: Any]]())
        XCTAssertEqual(source.scan(now: base.addingTimeInterval(2)).removedProcessGoneSessions, [key])
    }

    /// An entry past the adapter's session cap is never examined, so it is
    /// never remembered and never reported removed.
    func testEntryPastTheSessionCapIsNeverReportedRemoved() {
        let fs = FakeFileSystem()
        let kernel = Kernel()
        let source = adapter(fs, kernel)
        var entries: [[String: Any]] = []
        for index in 0...GrokLocalSource.maxSessions {
            let livePID = Int32(10_000 + index)
            kernel.set(livePID, Int64(index + 1))
            entries.append(["session_id": "s-\(index)", "pid": livePID, "cwd": cwd])
        }
        fs.addFile(rosterURL(), json: entries)
        XCTAssertEqual(source.scan(now: base).sessions.count, GrokLocalSource.maxSessions)
        for index in 0...GrokLocalSource.maxSessions { kernel.set(Int32(10_000 + index), nil) }
        fs.addFile(rosterURL(), json: [[String: Any]]())
        let removed = source.scan(now: base.addingTimeInterval(1)).removedProcessGoneSessions
        XCTAssertEqual(removed.count, GrokLocalSource.maxSessions)
        XCTAssertFalse(
            removed.contains(SessionKey(provider: "grok", providerSessionID: "s-\(GrokLocalSource.maxSessions)")))
    }
}
