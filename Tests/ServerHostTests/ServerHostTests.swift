import XCTest
import Darwin
import DomainCore
import Persistence
import RelayKit
import HookContract
import SessionSourceKit
import SessionStoreKit
@testable import ServerHost

final class ServerHostTests: XCTestCase {
    func testATooLongSocketLeavesNoStateFile() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-long-socket-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stateURL = directory.appendingPathComponent("state.json")
        let long = "/tmp/" + String(repeating: "s", count: 120)
        XCTAssertThrowsError(
            try ServerHost.start(
                socketPath: long, stateURL: stateURL,
                pumps: .disabled, sources: [])
        ) { error in
            guard case ServerHostError.socketPathTooLong = error else {
                return XCTFail("unexpected \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path + ".lock"))
    }

    var socketPath: String!
    var stateURL: URL!
    var directory: URL!
    var running: RunningServer?

    private func liveWorkingSession() -> SessionRecordV2 {
        let at = Date()
        return SessionRecordV2(
            identity: SessionIdentity(
                key: SessionKey(provider: "claude-code", providerSessionID: "s1"),
                process: nil),
            evidence: SessionEvidence(
                providerStatus: ProviderStatusEvidence(
                    activity: .working, source: .hook, confidence: .exact,
                    observedAt: at, activitySince: at, ingestSequence: 1, terminal: false),
                liveness: LivenessEvidence(assessment: .live, source: .hook, observedAt: at),
                attention: AttentionEvidence(state: .seen, source: .hook, observedAt: at),
                windowBinding: nil,
                metadata: MetadataEvidence(
                    cwd: "/tmp/proj", tty: nil, parentPID: nil,
                    processTree: [], lastObservedAt: at, closedAt: nil)),
            history: BoundedEventHistory(entries: []))
    }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-host-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        socketPath = "/tmp/aism-host-\(UUID().uuidString).sock"
        stateURL = directory.appendingPathComponent("state.json")
    }

    override func tearDownWithError() throws {
        running?.shutdown()
        running = nil
        try? FileManager.default.removeItem(at: directory)
    }

    @discardableResult
    private func sendEvent(id: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var noSigpipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            socketPath.utf8CString.withUnsafeBytes { source in
                raw.copyBytes(from: source.prefix(raw.count))
            }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, size)
            }
        }
        guard connected == 0 else { return false }
        let micros = Int64((Date().timeIntervalSince1970 * 1_000_000).rounded())
        let json =
            #"{"schemaVersion":2,"eventID":"\#(id)","provider":"claude-code","providerSessionID":"s1","hookEventName":"UserPromptSubmit","processTree":[],"observedAtMicros":\#(micros)}"#
        var payload = Data(json.utf8)
        payload.append(0x0A)
        return payload.withUnsafeBytes { raw in
            write(fd, raw.baseAddress, raw.count) == raw.count
        }
    }

    func testStartBringsUpServerAndSocketBecomesAlive() throws {
        XCTAssertFalse(ServerHost.isSocketAlive(path: socketPath))
        running = try ServerHost.start(socketPath: socketPath, stateURL: stateURL, pumps: .disabled)
        XCTAssertTrue(ServerHost.isSocketAlive(path: socketPath))
    }

    func testSecondStartOnSameSocketThrowsAlreadyRunning() throws {
        running = try ServerHost.start(socketPath: socketPath, stateURL: stateURL, pumps: .disabled)
        XCTAssertThrowsError(try ServerHost.start(socketPath: socketPath, stateURL: stateURL, pumps: .disabled)) {
            XCTAssertEqual($0 as? ServerHostError, .alreadyRunning)
        }
    }

    func testShutdownUnlinksSocket() throws {
        running = try ServerHost.start(socketPath: socketPath, stateURL: stateURL, pumps: .disabled)
        running?.shutdown()
        running = nil
        XCTAssertFalse(ServerHost.isSocketAlive(path: socketPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
    }

    func testStaleSocketNodeIsReclaimed() throws {
        // A leftover socket file with no listener must not block startup.
        FileManager.default.createFile(atPath: socketPath, contents: Data())
        running = try ServerHost.start(socketPath: socketPath, stateURL: stateURL, pumps: .disabled)
        XCTAssertTrue(ServerHost.isSocketAlive(path: socketPath))
    }

    func testStartIsRejectedWhenLockIsHeld() throws {
        // Hold the flock the way another instance would, WITHOUT any listener,
        // and assert start() refuses — this proves the guard is the lock, not
        // the connect-probe (which would pass since nothing is listening).
        let canonicalState = URL(fileURLWithPath: stateURL.path).resolvingSymlinksInPath().path
        let lockPath = canonicalState + ".lock"
        let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { flock(fd, LOCK_UN); close(fd) }
        XCTAssertEqual(flock(fd, LOCK_EX | LOCK_NB), 0)
        XCTAssertThrowsError(try ServerHost.start(socketPath: socketPath, stateURL: stateURL, pumps: .disabled)) {
            XCTAssertEqual($0 as? ServerHostError, .alreadyRunning)
        }
    }

    func testTwoHostsSharingStateButDifferentSocketsAreExclusive() throws {
        let socketA = "/tmp/aism-a-\(UUID().uuidString).sock"
        let socketB = "/tmp/aism-b-\(UUID().uuidString).sock"
        running = try ServerHost.start(socketPath: socketA, stateURL: stateURL, pumps: .disabled)
        XCTAssertThrowsError(try ServerHost.start(socketPath: socketB, stateURL: stateURL, pumps: .disabled)) {
            XCTAssertEqual($0 as? ServerHostError, .alreadyRunning)
        }
    }

    func testDoubleShutdownIsSafe() async throws {
        let host = try ServerHost.start(socketPath: socketPath, stateURL: stateURL, pumps: .disabled)
        await host.shutdownAsync()
        // Second shutdown (sync and async) must be a no-op, not a double
        // close of the lock fd.
        host.shutdown()
        await host.shutdownAsync()
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
        // Lock is released: a new host can start.
        let second = try ServerHost.start(socketPath: socketPath, stateURL: stateURL, pumps: .disabled)
        second.shutdown()
    }

    func testSynchronousShutdownDrainsEnqueuedEventsBeforeReleasingLock() throws {
        let host = try ServerHost.start(socketPath: socketPath, stateURL: stateURL, pumps: .disabled)
        running = host
        for index in 0..<10 {
            XCTAssertTrue(sendEvent(id: "sync-shutdown-\(index)"))
        }
        let deadline = Date().addingTimeInterval(3)
        while host.server.diagnosticsSnapshot().enqueued < 10, Date() < deadline {
            // State-based poll interval; the assertion is gated on the
            // observable enqueue count, not on elapsed time.
            usleep(10_000)
        }
        XCTAssertEqual(host.server.diagnosticsSnapshot().enqueued, 10)

        host.shutdown()
        let diagnostics = host.server.diagnosticsSnapshot()
        XCTAssertEqual(diagnostics.applied, diagnostics.enqueued)
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))

        running = try ServerHost.start(socketPath: socketPath, stateURL: stateURL, pumps: .disabled)
    }

    func testFailedShutdownFlushLeavesOverflowForTheNextHost() async throws {
        let host = try ServerHost.start(
            socketPath: socketPath, stateURL: stateURL, pumps: .disabled, sources: [])
        running = host
        defer { try? EventSpool.removeAll(host.spool) }
        // Quiesce startup replay before adding an event for the final drain.
        await host.pumps.stopAndWait()

        let drainingURL = URL(fileURLWithPath: host.spool.url.path + ".draining")
        let manager = FileManager.default
        try manager.removeItem(at: stateURL)
        try manager.createDirectory(at: stateURL, withIntermediateDirectories: false)
        let wire = WireEvent(
            schemaVersion: HookEventMapper.wireSchemaVersion, eventID: "shutdown-overflow",
            provider: "claude-code", providerSessionID: "shutdown-overflow",
            hookEventName: "UserPromptSubmit", notificationType: nil,
            cwd: nil, workspaceRoot: nil, tty: nil, parentPID: nil, processTree: [],
            observedAtMicros: Int64(Date().timeIntervalSince1970 * 1_000_000),
            parentStartTimeMicros: nil)
        XCTAssertTrue(
            EventSpool.append(
                try JSONEncoder().encode(wire), config: host.spool,
                deadline: MonotonicDeadline(budget: 1)))

        let failed = await host.shutdownAsync()
        guard case .persistenceFailed(_, .permissionDenied) = failed else {
            return XCTFail("expected the state directory at the file path to block the final flush")
        }
        let stateBeforeExit = await host.store.snapshot()
        XCTAssertNotNil(stateBeforeExit.sessions["claude-code#shutdown-overflow"])
        XCTAssertTrue(manager.fileExists(atPath: drainingURL.path))

        try manager.removeItem(at: stateURL)
        let restarted = try ServerHost.start(
            socketPath: socketPath, stateURL: stateURL, pumps: .disabled, sources: [])
        running = restarted
        let recovered = await restarted.shutdownAsync()
        guard case .clean = recovered else { return XCTFail("expected recovery to persist") }

        let saved = try XCTUnwrap(FileStateStore(fileURL: stateURL).loadForWriter())
        XCTAssertNotNil(saved.sessions["claude-code#shutdown-overflow"])
        XCTAssertFalse(manager.fileExists(atPath: drainingURL.path))
        XCTAssertFalse(manager.fileExists(atPath: host.spool.url.path))
    }

    func testRecoveryIsPersistedBeforeListening() throws {
        // Seed a live "working" session on disk.
        var s = MonitorState.empty
        s.sessions["claude-code#s1"] = liveWorkingSession()
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
        try e.encode(s).write(to: stateURL)
        running = try ServerHost.start(socketPath: socketPath, stateURL: stateURL, pumps: .disabled)
        // Read the file straight back (what `aism status` sees): must be stale already.
        let onDisk = FileStateStore(fileURL: stateURL).inspect()
        guard case .ok(let state) = onDisk else { return XCTFail("state not ok") }
        let effective = state.sessions["claude-code#s1"].map { SessionProjector.project($0, now: Date()) }
        XCTAssertEqual(effective?.lifecycle, .stale)
    }
}

/// The host now owns every periodic job, so both composition roots get
/// identical behaviour instead of two drifting copies.
final class HostPumpsTests: XCTestCase {

    /// Source double that reports one running session, no hooks involved.
    struct OneSessionSource: LocalSessionSource {
        let providerID = "claude-code"
        let verification = SourceVerification.verifiedOnReferenceMachine
        let sessionID: String
        func scan(now: Date, previous: KnownFileFacts) -> ScanResult {
            ScanResult(
                sessions: [
                    ObservedSession(
                        key: SessionKey(provider: providerID, providerSessionID: sessionID),
                        pid: nil, processStartTimeMicros: nil, cwd: "/tmp/local-project",
                        workspaceRoot: nil, startedAt: now, phase: .toolRunning, phaseAt: now,
                        transcriptAdvancedAt: now, transcriptSize: 1, basis: .structural)
                ],
                rosterReadable: true)
        }
    }

    var directory: URL!
    var socketPath: String!
    var stateURL: URL!
    var running: RunningServer?

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-pumps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        socketPath = "/tmp/aism-pumps-\(UUID().uuidString).sock"
        stateURL = directory.appendingPathComponent("state.json")
    }

    override func tearDownWithError() throws {
        running?.shutdown()
        running = nil
        try? FileManager.default.removeItem(at: directory)
    }

    /// The headline claim: with hooks entirely absent, a running session still
    /// becomes visible, and it is reported as heuristic rather than exact.
    func testLocalSourcesMakeASessionVisibleWithoutAnyHook() async throws {
        let host = try ServerHost.start(
            socketPath: socketPath, stateURL: stateURL,
            sources: [OneSessionSource(sessionID: "local-1")])
        running = host

        var record: SessionRecordV2?
        for _ in 0..<50 {
            record = await host.store.snapshot().sessions["claude-code#local-1"]
            if record != nil { break }
            // State-based poll interval with a five-second deadline.
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let found = try XCTUnwrap(record, "the local source never reached the store")
        let projected = SessionProjector.project(found, now: Date())
        XCTAssertEqual(projected.activity, .working)
        XCTAssertEqual(projected.confidence, .heuristic)
        XCTAssertEqual(projected.cwd, "/tmp/local-project")
    }

    func testLocalSourcesCanBeTurnedOff() async throws {
        let host = try ServerHost.start(
            socketPath: socketPath, stateURL: stateURL, pumps: .disabled,
            sources: [OneSessionSource(sessionID: "local-2")])
        running = host

        let barrier = try JSONSerialization.data(withJSONObject: [
            "session_id": "barrier-off",
            "cwd": "/tmp/barrier",
            "hook_event_name": "UserPromptSubmit",
        ])
        XCTAssertEqual(
            Relay.run(
                input: barrier, socketPath: socketPath, eventID: "barrier-off"),
            0)
        var barrierArrived = false
        for _ in 0..<250 {
            if await host.store.snapshot().sessions["claude-code#barrier-off"] != nil {
                barrierArrived = true
                break
            }
            // State-based poll interval for the socket/store barrier.
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(barrierArrived, "barrier event never reached the store")

        let snapshot = await host.store.snapshot()
        XCTAssertNil(snapshot.sessions["claude-code#local-2"])
        XCTAssertNil(host.pumps.localDiagnostics())
    }

    func testShutdownStopsThePumps() async throws {
        let fast = HostPumpConfiguration(
            lifecycleInterval: 0.05,
            maintenanceInterval: 0.05,
            spoolDrainInterval: 0.05,
            localSourceMinimumInterval: 0.05,
            localSourceSlowInterval: 0.05,
            localSourceIdleThreshold: 0.05)
        let host = try ServerHost.start(
            socketPath: socketPath, stateURL: stateURL, pumps: fast,
            sources: [OneSessionSource(sessionID: "local-3")])
        var sourceStarted = false
        for _ in 0..<50 {
            if await host.store.snapshot().sessions["claude-code#local-3"] != nil {
                sourceStarted = true
                break
            }
            // State-based poll interval: shutdown is tested only after a pump
            // has demonstrably applied at least one event.
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(sourceStarted, "local pump did not start")
        await host.shutdownAsync()
        running = nil

        let afterShutdown = await host.store.snapshot().appliedSequence
        // Intentional negative-observation window: ten cycles of the injected
        // fast pump prove that no periodic work survives shutdown.
        try await Task.sleep(nanoseconds: 500_000_000)
        let later = await host.store.snapshot().appliedSequence
        XCTAssertEqual(later, afterShutdown, "no pump may still be applying events")
    }

    /// A spooled event is replayed during bring-up, before anything else.
    func testStartDrainsAPreSeededSpool() async throws {
        let spool = EventSpool.Config.besideSocket(socketPath)
        let wire = WireEvent(
            schemaVersion: HookEventMapper.wireSchemaVersion, eventID: "seeded",
            provider: "claude-code", providerSessionID: "spooled-1",
            hookEventName: "UserPromptSubmit", notificationType: nil,
            cwd: "/tmp/spooled", workspaceRoot: nil, tty: nil, parentPID: nil, processTree: [],
            observedAtMicros: Int64(Date().timeIntervalSince1970 * 1_000_000),
            parentStartTimeMicros: nil)
        XCTAssertTrue(
            EventSpool.append(
                try JSONEncoder().encode(wire), config: spool,
                deadline: MonotonicDeadline(budget: 1)))

        let host = try ServerHost.start(
            socketPath: socketPath, stateURL: stateURL,
            pumps: .disabled)
        running = host
        var found = false
        for _ in 0..<50 {
            if await host.store.snapshot().sessions["claude-code#spooled-1"] != nil {
                found = true
                break
            }
            // State-based poll interval with a five-second deadline.
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertTrue(found)
        try? EventSpool.removeAll(spool)
    }

    /// The drain result used to be discarded at both call sites, so a drain
    /// that skipped invalid lines left no trace. The spool exists so events are
    /// not lost silently; losing some of them without saying so defeats that.
    func testDrainTotalsSurviveInsteadOfBeingDiscarded() async throws {
        let spool = EventSpool.Config.besideSocket(socketPath)
        let wire = WireEvent(
            schemaVersion: HookEventMapper.wireSchemaVersion, eventID: "counted",
            provider: "claude-code", providerSessionID: "counted-1",
            hookEventName: "UserPromptSubmit", notificationType: nil,
            cwd: "/tmp/counted", workspaceRoot: nil, tty: nil, parentPID: nil, processTree: [],
            observedAtMicros: Int64(Date().timeIntervalSince1970 * 1_000_000),
            parentStartTimeMicros: nil)
        XCTAssertTrue(
            EventSpool.append(
                try JSONEncoder().encode(wire), config: spool,
                deadline: MonotonicDeadline(budget: 1)))
        // One line that cannot decode, so `skippedInvalid` has something to say.
        XCTAssertTrue(
            EventSpool.append(
                Data("{\"not\":\"a wire event\"}".utf8),
                config: spool,
                deadline: MonotonicDeadline(budget: 1)))

        let host = try ServerHost.start(
            socketPath: socketPath, stateURL: stateURL,
            pumps: .disabled)
        running = host
        var totals = SpoolDrainer.Result()
        for _ in 0..<50 {
            totals = host.pumps.spoolDrainTotals()
            if totals.applied > 0 { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }

        XCTAssertGreaterThan(totals.applied, 0, "the valid line was applied and counted")
        XCTAssertGreaterThan(
            totals.skippedInvalid, 0,
            "the undecodable line was dropped and must be visible in the totals")
        try? EventSpool.removeAll(spool)
    }

    /// Startup runs one reconciliation from real process evidence, so a
    /// recovered session bound to a still-running process is reconfirmed
    /// right away instead of staying recovery-stale until the first periodic
    /// tick arms one interval after launch. The interval here is left at the
    /// production 30 s so nothing but the startup tick can be the cause.
    func testStartupReconfirmsABoundLiveProcessBeforeTheFirstPeriodicTick() async throws {
        let key = SessionKey(provider: "codex", providerSessionID: "restart-control")
        let pid = getpid()
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        XCTAssertEqual(proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size), size)
        let startMicros = Int64(info.pbi_start_tvsec) * 1_000_000 + Int64(info.pbi_start_tvusec)
        try persistLiveSession(key, pid: pid, startMicros: startMicros)

        let launched = Date()
        let host = try ServerHost.start(
            socketPath: socketPath, stateURL: stateURL,
            pumps: HostPumpConfiguration(lifecycleInterval: 30, localSourcesEnabled: false),
            sources: [])
        running = host

        let startupAllowance: TimeInterval = 5
        var confirmedAt: Date?
        while Date().timeIntervalSince(launched) < startupAllowance {
            let current = await host.store.snapshot()
            if current.sessions[key.storageKey]?.evidence.liveness.assessment == .live {
                confirmedAt = Date()
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let confirmed = try XCTUnwrap(
            confirmedAt,
            "the startup reconciliation must reconfirm the matching live process")
        XCTAssertLessThan(
            confirmed.timeIntervalSince(launched), startupAllowance,
            "reconfirmation must come from the startup tick, not from the 30 s periodic schedule")
    }

    /// The startup tick uses the same evidence rules as the periodic one: a
    /// recovered session whose process is gone is never confirmed live. It
    /// stays stale and enters the ordinary missing grace instead.
    func testStartupDoesNotConfirmARecoveredDeadProcess() async throws {
        let key = SessionKey(provider: "codex", providerSessionID: "restart-dead")
        // nosemgrep: aism-process-construction -- test spawns /usr/bin/true to obtain a reaped pid
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try child.run()
        child.waitUntilExit()
        // A reaped pid with a start time no live process can match.
        try persistLiveSession(key, pid: child.processIdentifier, startMicros: 1)

        let host = try ServerHost.start(
            socketPath: socketPath, stateURL: stateURL,
            pumps: HostPumpConfiguration(lifecycleInterval: 30, localSourcesEnabled: false),
            sources: [])
        running = host
        // Give the startup tick more than enough time to have run.
        try await Task.sleep(nanoseconds: 2_000_000_000)
        let current = await host.store.snapshot()
        let record = try XCTUnwrap(current.sessions[key.storageKey])
        switch record.evidence.liveness.assessment {
        case .staleSuspected(let reason, _):
            XCTAssertTrue(
                reason == .recovery || reason == .processMissing,
                "a dead recovered process stays stale, got \(reason)")
        case let other:
            XCTFail("a dead recovered process must not be confirmed live or ended at startup, got \(other)")
        }
    }

    /// No process can hold a fixture transcript, so the locator binds nothing
    /// and the recency window alone admits the session.
    struct NoRosterProcesses: RosterSessionProcessLocating {
        func locate(candidates: [RosterProcessCandidate], now: Date) -> [String: ProcessIdentity] {
            [:]
        }
    }

    private final class FirstQwenScanGate: RosterSessionProcessLocating, @unchecked Sendable {
        private let lock = NSLock()
        private let release = DispatchSemaphore(value: 0)
        private var calls = 0

        var scanCount: Int { lock.withLock { calls } }

        func locate(candidates: [RosterProcessCandidate], now: Date) -> [String: ProcessIdentity] {
            let isFirst = lock.withLock {
                calls += 1
                return calls == 1
            }
            if isFirst { _ = release.wait(timeout: .now() + 3) }
            return [:]
        }

        func unblock() { release.signal() }
    }

    func testAnOverlappingScanDoesNotCancelTheSlowQwenTick() async throws {
        try await assertNewQwenTranscriptIsFound(firstScanGate: FirstQwenScanGate())
    }

    /// Regression (sandbox, 2026-10-08): with no other local session observed,
    /// the pump cancelled its timer once quiet, and a Qwen transcript written
    /// deep below the watched roots never raised a vnode event, so a new Qwen
    /// session was never ingested. The slow tick must keep running while a
    /// roster is readable.
    func testANewQwenTranscriptIsFoundBySlowTickWhenNothingElseIsObserved() async throws {
        try await assertNewQwenTranscriptIsFound()
    }

    private func assertNewQwenTranscriptIsFound(firstScanGate: FirstQwenScanGate? = nil) async throws {
        let home = directory.appendingPathComponent("home")
        // The project and its chats directory already exist; only the
        // transcript appears later, which is a write the roots never see.
        let chats = home.appendingPathComponent(".qwen/projects/tmp-qwen-project/chats")
        try FileManager.default.createDirectory(at: chats, withIntermediateDirectories: true)
        let quick = HostPumpConfiguration(
            lifecycleInterval: 30,
            localSourceMinimumInterval: 0.05,
            localSourceSlowInterval: 0.1,
            localSourceIdleThreshold: 0.05)
        let locator: any RosterSessionProcessLocating =
            firstScanGate.map { $0 as any RosterSessionProcessLocating } ?? NoRosterProcesses()
        let host = try ServerHost.start(
            socketPath: socketPath, stateURL: stateURL, pumps: quick, providerHome: home,
            sources: [QwenCodeLocalSource(home: home, processLocator: locator)])
        running = host

        if let firstScanGate {
            defer { firstScanGate.unblock() }
            for _ in 0..<50 where firstScanGate.scanCount == 0 {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            XCTAssertEqual(firstScanGate.scanCount, 1, "the first scan must be in flight")
            // Let other timer ticks reach the idle threshold while the first
            // scan has not published the readable roster yet.
            try await Task.sleep(nanoseconds: 500_000_000)
        }

        // Let the pump scan an empty roster and go quiet past the idle threshold.
        var scannedEmpty = false
        for _ in 0..<50 {
            if host.pumps.localDiagnostics()?.perSource["qwen-code"] != nil {
                scannedEmpty = true
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(scannedEmpty, "the local pump never scanned the empty Qwen roster")
        // Intentional quiet window: several idle thresholds pass with nothing
        // observed, which is when the old pump cancelled its timer.
        try await Task.sleep(nanoseconds: 500_000_000)

        // A fixed date would age out of the freshness rules and turn this test
        // red a few hours after it was written; stamp the record with now.
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = #"{"type":"user","timestamp":"\#(stamp)","cwd":"/tmp/qwen-project"}"#
        try Data((line + "\n").utf8).write(to: chats.appendingPathComponent("qwen-late.jsonl"))

        var found = false
        for _ in 0..<50 {
            if await host.store.snapshot().sessions["qwen-code#qwen-late"] != nil {
                found = true
                break
            }
            // State-based poll interval with a five-second deadline.
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertTrue(found, "a Qwen transcript appearing after start was never ingested")
        if let firstScanGate {
            XCTAssertGreaterThan(firstScanGate.scanCount, 1, "the slow timer never scanned again")
        }
    }

    private func persistLiveSession(_ key: SessionKey, pid: Int32, startMicros: Int64) throws {
        let at = Date().addingTimeInterval(-5)
        let persisted = Reducer.reduce(
            .empty,
            SessionEvent(
                eventID: "\(key.providerSessionID)-start", schemaVersion: 1, source: .hook,
                observedAt: at, receivedAt: at,
                observation: SessionObservation(
                    key: key, cwd: "/tmp/\(key.providerSessionID)",
                    parentPID: pid, processTree: [pid], processStartTimeMicros: startMicros),
                kind: .userPromptSubmit))
        XCTAssertEqual(
            persisted.sessions[key.storageKey]?.identity.process,
            ProcessIdentity(pid: pid, startTimeMicros: startMicros))
        try FileStateStore(fileURL: stateURL).save(persisted)
    }
}
