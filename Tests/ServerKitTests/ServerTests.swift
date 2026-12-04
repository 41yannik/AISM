import XCTest
import DomainCore
import HookContract
import Persistence
import SessionStoreKit
@testable import ServerKit

@discardableResult
private func sendSocketLine(_ data: Data, to socketPath: String) -> Bool {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var noSigpipe: Int32 = 1
    setsockopt(
        fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe,
        socklen_t(MemoryLayout<Int32>.size))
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
    var payload = data
    payload.append(0x0A)
    return payload.withUnsafeBytes { raw in
        write(fd, raw.baseAddress, raw.count) == raw.count
    }
}

final class ServerTests: XCTestCase {

    /// Persistence double: the server tests only care about in-memory state.
    final class NullStore: StatePersisting, @unchecked Sendable {
        func loadForWriter() -> MonitorState? { nil }
        func save(_ state: MonitorState) throws {}
    }

    var socketPath: String!
    var store: SessionStore!
    var server: EventSocketServer!

    override func setUp() {
        // Keep the path short: sockaddr_un is limited to ~104 bytes.
        socketPath = "/tmp/aism-test-\(UUID().uuidString).sock"
        store = SessionStore(persistence: NullStore())
    }

    override func tearDown() {
        server?.stop()
        server = nil
    }

    /// Projects a stored record's activity for assertions (display form).
    func activity(_ state: MonitorState, _ storageKey: String) -> ActivityState? {
        state.sessions[storageKey].map { SessionProjector.project($0, now: Date()).activity }
    }

    func startServer(
        maxLineBytes: Int = 32_768,
        rateLimit: RateLimit = RateLimit(),
        deferValid: @escaping @Sendable (Data) -> Bool = { _ in false }
    ) throws {
        server = EventSocketServer(
            socketPath: socketPath, store: store,
            maxLineBytes: maxLineBytes, rateLimit: rateLimit,
            deferValid: deferValid
        )
        try server.start()
    }

    func wireData(
        eventID: String = UUID().uuidString,
        sessionID: String = "sess-1",
        hookEventName: String = "UserPromptSubmit",
        schemaVersion: Int = 2,
        provider: String = "claude-code",
        micros: Int64? = nil
    ) -> Data {
        let wire = WireEvent(
            schemaVersion: schemaVersion, eventID: eventID, provider: provider,
            providerSessionID: sessionID, hookEventName: hookEventName,
            notificationType: nil, cwd: "/tmp/proj", tty: nil, parentPID: nil,
            processTree: [], observedAtMicros: micros ?? Int64(Date().timeIntervalSince1970 * 1_000_000)
        )
        let encoder = JSONEncoder()
        return try! encoder.encode(wire)
    }

    /// Minimal blocking test client: connect, write one NDJSON line, close.
    @discardableResult
    func sendLine(_ data: Data) -> Bool {
        sendSocketLine(data, to: socketPath)
    }

    func waitUntil(
        timeout: TimeInterval = 3,
        _ message: String = "condition not met",
        _ condition: () async -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return }
            // State-based poll interval bounded by the deadline above.
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail(message)
    }

    // MARK: Tests

    func testStartCreatesSocketWithOwnerOnlyPermissions() throws {
        try startServer()
        let attributes = try FileManager.default.attributesOfItem(atPath: socketPath)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.int16Value, 0o600)
    }

    func testValidEventReachesStore() async throws {
        try startServer()
        XCTAssertTrue(sendLine(wireData()))
        await waitUntil("event did not reach store") {
            await self.activity(self.store.snapshot(), "claude-code#sess-1") == .working
        }
    }

    func testHealthProbeEchoesNonceWithoutTouchingEventsOrState() async throws {
        try startServer()
        let beforeDiagnostics = server.diagnosticsSnapshot()
        let beforeState = await store.snapshot()

        let result = HealthProbeClient.run(
            socketPath: socketPath, nonce: "probe-123", timeout: 1)

        guard case .success(let response) = result else {
            return XCTFail("expected successful health probe, got \(result)")
        }
        XCTAssertEqual(response.nonce, "probe-123")
        XCTAssertEqual(server.diagnosticsSnapshot(), beforeDiagnostics)
        let afterState = await store.snapshot()
        XCTAssertEqual(afterState, beforeState)
    }

    /// The probe path bypasses the rate limiter and every event counter, so a
    /// peer must not be able to batch unlimited replies out of one connection.
    func testHealthProbeBudgetPerConnectionIsEnforcedAndVisible() async throws {
        try startServer()
        let overBudget = EventSocketServer.maxProbesPerConnection + 3
        var payload = Data()
        for index in 0..<overBudget {
            payload += try JSONEncoder().encode(HealthProbeFrame(nonce: "budget-\(index)"))
            payload.append(0x0A)
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        var noSigpipe: Int32 = 1
        setsockopt(
            fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe,
            socklen_t(MemoryLayout<Int32>.size))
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
        XCTAssertEqual(connected, 0)
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let written = payload.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        XCTAssertEqual(written, payload.count)

        // Read until the server closes the connection.
        var received = Data()
        var chunk = [UInt8](repeating: 0, count: 1_024)
        while true {
            let count = read(fd, &chunk, chunk.count)
            if count <= 0 { break }
            received.append(contentsOf: chunk[0..<count])
        }
        let replies = received.split(separator: 0x0A).filter { !$0.isEmpty }
        XCTAssertEqual(
            replies.count, EventSocketServer.maxProbesPerConnection,
            "server answered more probes than the per-connection budget")

        await waitUntil("probe budget overrun was not recorded") {
            self.server.diagnosticsSnapshot().lastError == "probe budget exceeded"
        }
        XCTAssertEqual(server.diagnosticsSnapshot().accepted, 0)
        XCTAssertEqual(server.diagnosticsSnapshot().linesRead, 0)
    }

    func testHealthProbeRejectsWrongNonceAndInvalidResponse() throws {
        let wrong = try JSONEncoder().encode(HealthProbeResultFrame(nonce: "other"))
        guard
            case .failure(let wrongFailure) = HealthProbeClient.validate(
                response: wrong, expectedNonce: "expected")
        else {
            return XCTFail("wrong nonce should fail")
        }
        XCTAssertEqual(wrongFailure, .nonceMismatch)

        guard
            case .failure(let invalidFailure) = HealthProbeClient.validate(
                response: Data("{}".utf8), expectedNonce: "expected")
        else {
            return XCTFail("invalid result should fail")
        }
        XCTAssertEqual(invalidFailure, .invalidResponse)
    }

    func testHealthProbeTimesOutAgainstSilentPeer() throws {
        let listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listenFD, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            socketPath.utf8CString.withUnsafeBytes { source in
                raw.copyBytes(from: source.prefix(raw.count))
            }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFD, $0, size)
            }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(listenFD, 1), 0)
        let closed = expectation(description: "silent server closed")
        DispatchQueue.global().async {
            let client = accept(listenFD, nil, nil)
            if client >= 0 {
                // Deliberate protocol silence: the client timeout is the
                // behavior under test, and the peer closes only afterward.
                usleep(250_000)
                close(client)
            }
            close(listenFD)
            closed.fulfill()
        }

        let result = HealthProbeClient.run(
            socketPath: socketPath, nonce: "timeout", timeout: 0.05)
        guard case .failure(let reason) = result else {
            return XCTFail("silent peer should time out")
        }
        XCTAssertEqual(reason, .timeout)
        wait(for: [closed], timeout: 1)
        unlink(socketPath)
    }

    func testOversizedHealthProbeIsRejectedWithoutStateMutation() async throws {
        try startServer(maxLineBytes: 48)
        let before = await store.snapshot()
        let result = HealthProbeClient.run(
            socketPath: socketPath, nonce: String(repeating: "n", count: 40), timeout: 0.3)
        if case .success = result { XCTFail("oversized probe must not succeed") }
        await waitUntil("oversized probe was not recorded") {
            self.server.diagnosticsSnapshot().oversized == 1
        }
        let after = await store.snapshot()
        XCTAssertEqual(after, before)
        XCTAssertEqual(server.diagnosticsSnapshot().accepted, 0)
    }

    func testHealthProbeCoexistsWithParallelProviderEvents() async throws {
        try startServer(rateLimit: RateLimit(maxEvents: 500, perSeconds: 10))
        let payloads = (0..<8).map { index in
            wireData(eventID: "parallel-\(index)", sessionID: "parallel-\(index)")
        }
        let path = socketPath!
        DispatchQueue.concurrentPerform(iterations: 8) { index in
            sendSocketLine(payloads[index], to: path)
        }
        let probe = HealthProbeClient.run(
            socketPath: socketPath, nonce: "parallel-probe", timeout: 1)
        guard case .success = probe else { return XCTFail("probe failed beside provider events") }
        await waitUntil("parallel events did not settle") {
            await self.store.snapshot().sessions.count == 8
        }
        XCTAssertEqual(server.diagnosticsSnapshot().accepted, 8)
    }

    func testInvalidJSONIsDropped() async throws {
        try startServer()
        sendLine(Data("this is not json".utf8))
        await waitUntil("drop not recorded") {
            self.server.diagnosticsSnapshot().dropped >= 1
        }
        let snapshot = await store.snapshot()
        XCTAssertTrue(snapshot.sessions.isEmpty)
    }

    func testUnknownHookEventNameIsRejected() async throws {
        try startServer()
        sendLine(wireData(hookEventName: "PreToolUse"))
        await waitUntil("drop not recorded") {
            self.server.diagnosticsSnapshot().dropped >= 1
        }
        let snapshot = await store.snapshot()
        XCTAssertTrue(snapshot.sessions.isEmpty)
    }

    func testUnsupportedSchemaVersionIsRejected() async throws {
        try startServer()
        sendLine(wireData(schemaVersion: 1))
        await waitUntil("drop not recorded") {
            self.server.diagnosticsSnapshot().dropped >= 1
        }
        let snapshot = await store.snapshot()
        XCTAssertTrue(snapshot.sessions.isEmpty)
    }

    func testReceiverBoundaryRejectsForeignProviderAndFutureTimestamp() async throws {
        try startServer()
        sendLine(wireData(eventID: "foreign", provider: "other-provider"))
        let futureMicros = Int64(
            (Date().addingTimeInterval(HookEventMapper.maxFutureSkew + 30)
                .timeIntervalSince1970 * 1_000_000).rounded()
        )
        sendLine(wireData(eventID: "future", micros: futureMicros))
        await waitUntil("receiver validation drops not recorded") {
            self.server.diagnosticsSnapshot().invalid >= 2
        }
        let snapshot = await store.snapshot()
        XCTAssertTrue(snapshot.sessions.isEmpty)
    }

    func testOversizedPayloadIsDropped() async throws {
        try startServer(maxLineBytes: 128)
        sendLine(Data(repeating: 0x41, count: 1_024))
        await waitUntil("drop not recorded") {
            self.server.diagnosticsSnapshot().dropped >= 1
        }
        let snapshot = await store.snapshot()
        XCTAssertTrue(snapshot.sessions.isEmpty)
    }

    func testRateLimitDropsExcessEvents() async throws {
        try startServer(rateLimit: RateLimit(maxEvents: 3, perSeconds: 10))
        for index in 0..<5 {
            sendLine(wireData(eventID: "evt-\(index)", sessionID: "sess-\(index)"))
        }
        await waitUntil("not all events processed") {
            let diagnostics = self.server.diagnosticsSnapshot()
            return diagnostics.decoded == 5
        }
        let diagnostics = server.diagnosticsSnapshot()
        XCTAssertEqual(diagnostics.accepted, 5)
        XCTAssertEqual(diagnostics.dropped, 2)
        XCTAssertEqual(diagnostics.droppedCapacity, 2)
    }

    func testInvalidLinesUseHardIngressCapButNotValidProcessingBudget() async throws {
        try startServer(rateLimit: RateLimit(maxEvents: 3, perSeconds: 10))
        for _ in 0..<5 {
            sendLine(Data("not-json".utf8))
        }
        await waitUntil("invalid burst was not fully processed") {
            self.server.diagnosticsSnapshot().dropped >= 5
        }
        var diagnostics = server.diagnosticsSnapshot()
        XCTAssertEqual(diagnostics.invalid, 5)
        XCTAssertEqual(diagnostics.dropped, 5)
        XCTAssertEqual(diagnostics.droppedInvalid, 5)

        sendLine(wireData(eventID: "valid-after-invalid"))
        await waitUntil("valid line was not applied") {
            self.server.diagnosticsSnapshot().applied >= 1
        }
        diagnostics = server.diagnosticsSnapshot()
        XCTAssertEqual(diagnostics.accepted, 1)
        let snapshot = await store.snapshot()
        XCTAssertFalse(snapshot.sessions.isEmpty)
    }

    func testValidBurstAboveBudgetIsDeferredWithoutLoss() async throws {
        final class DeferredLines: @unchecked Sendable {
            private let lock = NSLock()
            private var lines: [Data] = []
            func append(_ data: Data) -> Bool {
                lock.lock(); defer { lock.unlock() }
                lines.append(data)
                return true
            }
            var count: Int {
                lock.lock(); defer { lock.unlock() }
                return lines.count
            }
        }
        let deferred = DeferredLines()
        try startServer(
            rateLimit: RateLimit(maxEvents: 3, perSeconds: 10),
            deferValid: { deferred.append($0) })
        for index in 0..<5 {
            sendLine(
                wireData(
                    eventID: "defer-\(index)", sessionID: "s-\(index)"))
        }
        await waitUntil("valid overflow was not deferred") {
            self.server.diagnosticsSnapshot().decoded == 5
        }

        let diagnostics = server.diagnosticsSnapshot()
        XCTAssertEqual(diagnostics.enqueued, 3)
        XCTAssertEqual(diagnostics.deferred, 2)
        XCTAssertEqual(deferred.count, 2)
        XCTAssertEqual(diagnostics.droppedCapacity, 0)
        XCTAssertEqual(diagnostics.dropped, 0)
    }

    func testSameMicrosecondBurstDoesNotRewindStatus() async throws {
        try startServer()
        // working at t, then finished slightly later; delivered on separate
        // connections. FIFO ingestion + micros must never leave it "working".
        // Keep the observations inside the production hook TTL. A fixed
        // epoch-era timestamp now correctly projects as expired/unknown.
        let base = Int64(Date().timeIntervalSince1970 * 1_000_000)
        sendLine(wireData(eventID: "a", sessionID: "s1", hookEventName: "UserPromptSubmit", micros: base))
        sendLine(wireData(eventID: "b", sessionID: "s1", hookEventName: "Stop", micros: base + 500))
        await waitUntil("did not settle on finished") {
            await self.activity(self.store.snapshot(), "claude-code#s1") == .turnFinished
        }
        // Re-deliver the older event late; it must not resurrect "working".
        sendLine(wireData(eventID: "a", sessionID: "s1", hookEventName: "UserPromptSubmit", micros: base))
        await waitUntil("late duplicate was not accepted") {
            self.server.diagnosticsSnapshot().accepted >= 3
        }
        await server.shutdown()
        let a = activity(await store.snapshot(), "claude-code#s1")
        XCTAssertEqual(a, .turnFinished, "an older re-delivered event rewound the status")
    }

    func testManyParallelEventsConvergeDeterministically() async throws {
        try startServer(rateLimit: RateLimit(maxEvents: 5_000, perSeconds: 60))
        for i in 0..<200 {
            sendLine(
                wireData(
                    eventID: "e-\(i)", sessionID: "s\(i % 5)",
                    hookEventName: "UserPromptSubmit", micros: Int64(3_000_000_000_000 + i)))
        }
        await waitUntil("did not converge to 5 sessions") {
            await self.store.snapshot().sessions.count == 5
        }
        let snap = await store.snapshot()
        XCTAssertEqual(snap.sessions.count, 5)
    }

    func testSilentPeerIsDisconnectedByReadTimeout() throws {
        server = EventSocketServer(socketPath: socketPath, store: store, readTimeout: 0.3)
        try server.start()

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            socketPath.utf8CString.withUnsafeBytes { src in
                raw.copyBytes(from: src.prefix(raw.count))
            }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, size) }
        }
        XCTAssertEqual(connected, 0)

        // Never send a newline. A client-side timeout longer than the server's
        // read timeout lets us observe the server closing us out (EOF = 0).
        var clientTimeout = timeval(tv_sec: 2, tv_usec: 500_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &clientTimeout, socklen_t(MemoryLayout<timeval>.size))
        var byte: UInt8 = 0
        let n = read(fd, &byte, 1)
        XCTAssertEqual(n, 0, "server should have closed the idle connection after its read timeout")
    }

    func testShutdownDrainsEnqueuedEventsBeforeReturning() async throws {
        try startServer()
        for i in 0..<50 {
            sendLine(
                wireData(
                    eventID: "e-\(i)", sessionID: "s1",
                    hookEventName: "UserPromptSubmit", micros: Int64(4_000_000 + i)))
        }
        await server.shutdown()
        // After the barrier every accepted event has been applied.
        let d = server.diagnosticsSnapshot()
        XCTAssertEqual(d.applied, d.enqueued)
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
    }

    func testGranularCountersDistinguishInvalidFromApplied() async throws {
        try startServer()
        sendLine(wireData(eventID: "ok", sessionID: "s1", hookEventName: "UserPromptSubmit", micros: 1))
        sendLine(Data("garbage".utf8))
        // Gate on the actor so both lines have been processed, then drain via
        // the shutdown barrier: reading the counters after the drain quiesces
        // all concurrent writes, so the snapshot copy is never torn.
        await waitUntil("valid event not applied") {
            await self.store.snapshot().sessions["claude-code#s1"] != nil
        }
        await waitUntil("garbage not dropped") {
            self.server.diagnosticsSnapshot().dropped >= 1
        }
        await server.shutdown()
        let d = server.diagnosticsSnapshot()
        // The valid event decoded and applied; the garbage counted as invalid,
        // not silently folded into "accepted".
        XCTAssertEqual(d.decoded, 1)
        XCTAssertGreaterThanOrEqual(d.invalid, 1)
        XCTAssertEqual(d.applied, 1)
    }
}
