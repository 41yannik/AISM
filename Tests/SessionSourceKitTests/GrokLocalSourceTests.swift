import XCTest
import DomainCore
@testable import SessionSourceKit

final class GrokLocalSourceTests: XCTestCase {

    let home = URL(fileURLWithPath: "/fake/home")
    let now = Date(timeIntervalSince1970: 1_785_500_000)
    let sessionID = "019fb7c3-bfea-7723-a150-f5dde98165bf"
    let pid: Int32 = 68976
    let cwd = "/Users/tester/Projects/Example"
    let openedAt = "2026-07-31T10:41:28.774761Z"
    let startTimeMicros: Int64 = 1_785_499_000_000_000

    var fs: FakeFileSystem!

    override func setUp() {
        fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".grok"))
    }

    private var rosterURL: URL {
        home.appendingPathComponent(".grok/active_sessions.json")
    }

    private func addRoster(_ entries: [[String: Any]]) {
        fs.addFile(rosterURL, json: entries)
    }

    private func source(
        startTimes: [Int32: Int64],
        ancestry: [Int32: [Int32]] = [:]
    ) -> GrokLocalSource {
        GrokLocalSource(
            home: home,
            fileSystem: fs.system,
            processStartTime: FakeProcessStartTime(startTimes: startTimes),
            processAncestry: FakeProcessAncestry(trees: ancestry),
            processLocator: FakeRosterProcessLocator(startTimes: startTimes))
    }

    func testReadableRosterWithoutSessionFileRemainsUnbound() throws {
        addRoster([
            [
                "session_id": sessionID,
                "pid": pid,
                "cwd": cwd,
                "opened_at": openedAt,
            ]
        ])
        let result = source(startTimes: [pid: startTimeMicros]).scan(now: now)
        XCTAssertTrue(result.rosterReadable)
        let session = try XCTUnwrap(result.sessions.first)
        XCTAssertEqual(result.sessions.count, 1)
        XCTAssertEqual(session.key.provider, "grok")
        XCTAssertEqual(session.key.providerSessionID, sessionID)
        XCTAssertEqual(session.cwd, cwd)
        XCTAssertEqual(session.workspaceRoot, cwd)
        XCTAssertNil(session.pid)
        XCTAssertNil(session.processStartTimeMicros)
        XCTAssertEqual(session.phase, .indeterminate)
        XCTAssertEqual(session.basis, .rosterOnly)
        let expectedStart = GrokLocalSource.parseOpenedAt(openedAt)
        XCTAssertEqual(session.startedAt, expectedStart)
    }

    func testMissingRosterIsNotEmptyRunning() {
        let result = source(startTimes: [:]).scan(now: now)
        XCTAssertFalse(result.rosterReadable)
        XCTAssertFalse(result.rosterOversized, "absent is a channel loss, not a size cap")
        XCTAssertTrue(result.sessions.isEmpty)
        XCTAssertTrue(result.processGoneSessions.isEmpty)
    }

    /// Kernel leg of B7 (C1): a listed entry whose PID the kernel does not run
    /// is reported as gone, so the scanner may end its unbound record.
    func testDeadPIDIsDropped() {
        addRoster([
            [
                "session_id": sessionID,
                "pid": pid,
                "cwd": cwd,
                "opened_at": openedAt,
            ]
        ])
        let result = source(startTimes: [:]).scan(now: now)
        XCTAssertTrue(result.rosterReadable)
        XCTAssertTrue(result.sessions.isEmpty)
        XCTAssertEqual(result.diagnostics.skippedNotRunning, 1)
        XCTAssertEqual(
            result.processGoneSessions,
            [SessionKey(provider: "grok", providerSessionID: sessionID)])
    }

    /// Roster removal says nothing about the kernel; an empty readable roster
    /// reports no gone keys, and an unparsable entry is not a session key.
    func testEmptyOrUnparsableRosterReportsNoProcessGone() {
        addRoster([])
        XCTAssertTrue(source(startTimes: [:]).scan(now: now).processGoneSessions.isEmpty)
        addRoster([["session_id": "../escape", "pid": pid, "cwd": cwd]])
        let unparsable = source(startTimes: [:]).scan(now: now)
        XCTAssertTrue(unparsable.rosterReadable)
        XCTAssertTrue(unparsable.processGoneSessions.isEmpty)
    }

    /// The adapter's own session cap bounds what it examines; an entry past
    /// the cap is never reported gone (C1).
    func testEntriesPastTheSessionCapAreNeverProcessGone() {
        var entries: [[String: Any]] = []
        var startTimes: [Int32: Int64] = [:]
        for index in 0..<GrokLocalSource.maxSessions {
            let livePID = Int32(10_000 + index)
            startTimes[livePID] = Int64(index + 1)
            entries.append(["session_id": "live-\(index)", "pid": livePID, "cwd": cwd])
        }
        entries.append(["session_id": "dead-past-cap", "pid": 99_999, "cwd": cwd])
        addRoster(entries)
        let result = source(startTimes: startTimes).scan(now: now)
        XCTAssertEqual(result.sessions.count, GrokLocalSource.maxSessions)
        XCTAssertTrue(result.processGoneSessions.isEmpty)
        XCTAssertEqual(result.diagnostics.skippedNotRunning, 0)
    }

    /// E2: a roster over the size cap is unreadable, but flagged as oversized
    /// so the scanner does not read it as a loss of the channel.
    func testOversizedRosterIsFlaggedNotLost() {
        fs.addFile(rosterURL, Data(repeating: 0x20, count: GrokLocalSource.maxRosterBytes + 1))
        let result = source(startTimes: [:]).scan(now: now)
        XCTAssertFalse(result.rosterReadable)
        XCTAssertTrue(result.rosterOversized)
        XCTAssertTrue(result.sessions.isEmpty)
    }

    /// Adapter to scanner: a session bound in scan n whose locator returns
    /// nothing in scan n+1 (lsof timeout) keeps its store identity, so neither
    /// the unreadable-roster mark nor the kernel end may touch it.
    func testLocatorDropoutDoesNotHandTheRecordToTheUnboundEndPaths() {
        fs.addFile(
            GrokLocalSource.eventsURL(home: home, cwd: cwd, sessionID: sessionID),
            Data(), modifiedAt: now)
        addRoster([["session_id": sessionID, "pid": pid, "cwd": cwd, "opened_at": openedAt]])
        let key = SessionKey(provider: "grok", providerSessionID: sessionID)
        let boundSource = source(startTimes: [pid: startTimeMicros])
        let droppedSource = GrokLocalSource(
            home: home, fileSystem: fs.system,
            processStartTime: FakeProcessStartTime(startTimes: [pid: startTimeMicros]),
            processAncestry: FakeProcessAncestry(trees: [:]),
            processLocator: FakeRosterProcessLocator(startTimes: [:]))

        let scanN = boundSource.scan(now: now)
        XCTAssertEqual(scanN.sessions.first?.pid, pid)
        let first = LocalSourceScanner.diff(
            previous: .empty, results: [("grok", scanN)],
            knownKeys: [], endedKeys: [], now: now)
        XCTAssertEqual(
            first.ledger.entries[key.storageKey]?.processIdentity,
            ProcessIdentity(pid: pid, startTimeMicros: startTimeMicros))

        let scanN1 = droppedSource.scan(now: now.addingTimeInterval(30))
        XCTAssertNil(scanN1.sessions.first?.pid, "locator dropout: unbound observation")
        let second = LocalSourceScanner.diff(
            previous: first.ledger, results: [("grok", scanN1)],
            knownKeys: [key.storageKey], endedKeys: [], identifiedKeys: [key.storageKey],
            now: now.addingTimeInterval(30))
        XCTAssertNil(second.ledger.entries[key.storageKey]?.processIdentity)

        // Roster lost afterwards: the store identity keeps the unreadable mark away.
        let lostFS = FakeFileSystem()
        lostFS.addDirectory(home.appendingPathComponent(".grok"))
        let lostSource = GrokLocalSource(
            home: home, fileSystem: lostFS.system,
            processStartTime: FakeProcessStartTime(startTimes: [pid: startTimeMicros]),
            processAncestry: FakeProcessAncestry(trees: [:]),
            processLocator: FakeRosterProcessLocator(startTimes: [:]))
        var ledger = second.ledger
        for seconds in stride(from: 60, through: 300, by: 30) {
            let output = LocalSourceScanner.diff(
                previous: ledger,
                results: [("grok", lostSource.scan(now: now.addingTimeInterval(Double(seconds))))],
                knownKeys: [key.storageKey], endedKeys: [], identifiedKeys: [key.storageKey],
                now: now.addingTimeInterval(Double(seconds)))
            XCTAssertTrue(output.events.isEmpty, "t=\(seconds)")
            ledger = output.ledger
        }

        // Negative control: the same dark period WITHOUT the store identity
        // does mark the unbound entry, so the exclusion is what protects it.
        var unprotected = second.ledger
        var unprotectedKinds: [EventKind] = []
        for seconds in stride(from: 60, through: 300, by: 30) {
            let output = LocalSourceScanner.diff(
                previous: unprotected,
                results: [("grok", lostSource.scan(now: now.addingTimeInterval(Double(seconds))))],
                knownKeys: [key.storageKey], endedKeys: [],
                now: now.addingTimeInterval(Double(seconds)))
            unprotectedKinds += output.events.map(\.kind)
            unprotected = output.ledger
        }
        XCTAssertEqual(unprotectedKinds, [.markStale(reason: "recovery")])
        XCTAssertEqual(
            unprotected.entries[key.storageKey]?.rosterUnreadableStaleAt,
            now.addingTimeInterval(60))

        // Kernel leg afterwards: processMissing as today, but no pending end.
        let deadSource = GrokLocalSource(
            home: home, fileSystem: fs.system,
            processStartTime: FakeProcessStartTime(startTimes: [:]),
            processAncestry: FakeProcessAncestry(trees: [:]),
            processLocator: FakeRosterProcessLocator(startTimes: [:]))
        for seconds in stride(from: 330, through: 420, by: 30) {
            let scan = deadSource.scan(now: now.addingTimeInterval(Double(seconds)))
            XCTAssertEqual(scan.processGoneSessions, [key])
            let output = LocalSourceScanner.diff(
                previous: ledger, results: [("grok", scan)],
                knownKeys: [key.storageKey], endedKeys: [], identifiedKeys: [key.storageKey],
                now: now.addingTimeInterval(Double(seconds)))
            XCTAssertFalse(output.events.map(\.kind).contains(.endedByReconciliation), "t=\(seconds)")
            XCTAssertTrue(output.ledger.pendingKernelEnds.isEmpty, "t=\(seconds)")
            ledger = output.ledger
        }
        XCTAssertNil(ledger.entries[key.storageKey], "processMissing emitted as today, entry dropped")
    }

    func testMalformedJSONReportsUnreadable() {
        fs.addFile(rosterURL, Data("{not-json".utf8))
        let result = source(startTimes: [:]).scan(now: now)
        XCTAssertFalse(result.rosterReadable)
        XCTAssertTrue(result.sessions.isEmpty)
    }

    func testVerificationLevelIsPathsVerifiedOnly() {
        XCTAssertEqual(
            GrokLocalSource(home: home, fileSystem: fs.system).verification,
            .pathsVerifiedOnly)
    }

    /// Window labels need editor/terminal ancestry (agent → shell → host).
    func testGrokObservedSessionIncludesProcessAncestry() throws {
        fs.addFile(
            GrokLocalSource.eventsURL(home: home, cwd: cwd, sessionID: sessionID),
            Data(), modifiedAt: now)
        let shell: Int32 = 7000
        let editor: Int32 = 6000
        addRoster([
            [
                "session_id": sessionID,
                "pid": pid,
                "cwd": cwd,
                "opened_at": openedAt,
            ]
        ])
        let result = source(
            startTimes: [pid: startTimeMicros],
            ancestry: [pid: [pid, shell, editor]]
        ).scan(now: now)
        let session = try XCTUnwrap(result.sessions.first)
        XCTAssertEqual(session.processTree, [pid, shell, editor])
    }

    func testFallbackWithTheSameSessionIDInTwoDirectoriesStaysUnbound() throws {
        let root = home.appendingPathComponent(".grok/sessions")
        fs.addDirectory(root)
        for name in ["first", "second"] {
            fs.addFile(root.appendingPathComponent("\(name)/\(sessionID)/events.jsonl"), Data(), modifiedAt: now)
        }
        addRoster([["session_id": sessionID, "pid": pid, "cwd": "/fixture/moved", "opened_at": openedAt]])
        let result = source(startTimes: [pid: startTimeMicros]).scan(now: now)
        let session = try XCTUnwrap(result.sessions.first)
        XCTAssertNil(session.pid)
        XCTAssertTrue(session.processTree.isEmpty)
        XCTAssertEqual(session.basis, .rosterOnly)
        XCTAssertEqual(result.diagnostics.transcriptsRead, 0)
    }

    /// Unchanged events still attach a fresh process tree for host labels.
    func testUnchangedEventsPathStillIncludesProcessAncestry() throws {
        let shell: Int32 = 7001
        let editor: Int32 = 6001
        let eventsURL = GrokLocalSource.eventsURL(
            home: home, cwd: cwd, sessionID: sessionID)
        let modifiedAt = Date(timeIntervalSince1970: 1_785_500_100)
        let payload = Data(
            #"{"ts":"2026-08-03T10:00:00.000Z","type":"turn_ended"}"#.utf8 + [0x0A])
        fs.addFile(eventsURL, payload, modifiedAt: modifiedAt)
        addRoster([
            [
                "session_id": sessionID,
                "pid": pid,
                "cwd": cwd,
                "opened_at": openedAt,
            ]
        ])
        let key = SessionKey(provider: "grok", providerSessionID: sessionID)
        let previous: KnownFileFacts = [
            key.storageKey: FileFacts(
                size: Int64(payload.count), modifiedAt: modifiedAt)
        ]
        let result = source(
            startTimes: [pid: startTimeMicros],
            ancestry: [pid: [pid, shell, editor]]
        ).scan(now: now, previous: previous)
        let session = try XCTUnwrap(result.sessions.first)
        XCTAssertEqual(session.basis, .unchanged)
        XCTAssertEqual(session.processTree, [pid, shell, editor])
    }
}
