import XCTest
import Darwin
import DomainCore
import HookContract
import Persistence
@testable import ServerKit
import SessionStoreKit
@testable import RelayKit

final class EventSpoolTests: XCTestCase {

    var directory: URL!
    var config: EventSpool.Config!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-spool-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        config = EventSpool.Config(url: directory.appendingPathComponent("spool.ndjson"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func budget(_ seconds: TimeInterval = 1) -> MonotonicDeadline {
        MonotonicDeadline(budget: seconds)
    }

    private func lines(of url: URL) -> [String] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    func testAppendCreatesOwnerOnlyFileAndTerminatesTheLine() throws {
        XCTAssertTrue(EventSpool.append(Data(#"{"a":1}"#.utf8), config: config, deadline: budget()))
        let attributes = try FileManager.default.attributesOfItem(atPath: config.url.path)
        XCTAssertEqual(attributes[.posixPermissions] as? NSNumber, 0o600)
        XCTAssertEqual(lines(of: config.url), [#"{"a":1}"#])
    }

    func testAppendKeepsOrderAndDoesNotDoubleTerminate() {
        XCTAssertTrue(EventSpool.append(Data("first\n".utf8), config: config, deadline: budget()))
        XCTAssertTrue(EventSpool.append(Data("second".utf8), config: config, deadline: budget()))
        XCTAssertEqual(lines(of: config.url), ["first", "second"])
    }

    func testAppendRejectsEmptyPayload() {
        XCTAssertFalse(EventSpool.append(Data(), config: config, deadline: budget()))
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.url.path))
    }

    /// Overflow drops the NEWEST line. A hook process must never do bulk I/O
    /// to make room.
    func testAppendStopsAtSizeCapWithoutRewritingTheFile() throws {
        let small = EventSpool.Config(url: config.url, maxBytes: 40)
        XCTAssertTrue(
            EventSpool.append(
                Data(String(repeating: "x", count: 39).utf8),
                config: small, deadline: budget()))
        let sizeAfterFirst =
            try FileManager.default
            .attributesOfItem(atPath: small.url.path)[.size] as? Int
        XCTAssertFalse(EventSpool.append(Data("dropped".utf8), config: small, deadline: budget()))
        XCTAssertEqual(
            try FileManager.default
                .attributesOfItem(atPath: small.url.path)[.size] as? Int, sizeAfterFirst)
    }

    /// A contended spool must not hold a provider's hook process.
    func testAppendReturnsQuicklyWhenLockIsHeld() throws {
        let holder = open(config.url.path, O_CREAT | O_WRONLY | O_APPEND, 0o600)
        XCTAssertGreaterThanOrEqual(holder, 0)
        XCTAssertEqual(flock(holder, LOCK_EX | LOCK_NB), 0)
        defer { flock(holder, LOCK_UN); close(holder) }

        let started = Date()
        XCTAssertFalse(EventSpool.append(Data("blocked".utf8), config: config, deadline: budget()))
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5)
    }

    // MARK: claim / finish

    func testClaimReturnsNilWhenNothingSpooled() {
        XCTAssertNil(EventSpool.claimForDraining(config))
    }

    func testClaimMovesTheSpoolAsideSoConcurrentRelaysKeepWriting() throws {
        XCTAssertTrue(EventSpool.append(Data("one".utf8), config: config, deadline: budget()))
        let claimed = try XCTUnwrap(EventSpool.claimForDraining(config))
        XCTAssertEqual(String(decoding: claimed, as: UTF8.self), "one\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.url.path))

        // A relay writing during the drain starts a fresh spool.
        XCTAssertTrue(EventSpool.append(Data("two".utf8), config: config, deadline: budget()))
        EventSpool.finishDraining(config)
        XCTAssertEqual(lines(of: config.url), ["two"])
    }

    /// A crash between claim and finish must not lose the claimed events.
    func testClaimRecoversAnOrphanedDrainingFileAndMergesPendingLines() throws {
        try Data("orphan\n".utf8).write(to: URL(fileURLWithPath: config.url.path + ".draining"))
        XCTAssertTrue(EventSpool.append(Data("fresh".utf8), config: config, deadline: budget()))

        let claimed = try XCTUnwrap(EventSpool.claimForDraining(config))
        XCTAssertEqual(String(decoding: claimed, as: UTF8.self), "orphan\nfresh\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.url.path))
    }

    func testRemoveAllDeletesBothFilesAndIsIdempotent() throws {
        XCTAssertTrue(EventSpool.append(Data("one".utf8), config: config, deadline: budget()))
        _ = EventSpool.claimForDraining(config)
        XCTAssertTrue(EventSpool.append(Data("two".utf8), config: config, deadline: budget()))

        let draining = config.url.path + ".draining"
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: draining),
            "precondition: a claimed spool exists")
        try EventSpool.removeAll(config)
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: draining))
        try EventSpool.removeAll(config)
    }

    /// Scoped to the socket PATH, not its directory: two hosts sharing a
    /// directory with different sockets must not drain each other's events.
    func testConfigIsScopedToTheSocketPath() {
        XCTAssertEqual(
            EventSpool.Config.besideSocket("/tmp/aism/events.sock").url.path,
            "/tmp/aism/events.sock.spool.ndjson")
        XCTAssertNotEqual(
            EventSpool.Config.besideSocket("/tmp/aism/a.sock").url,
            EventSpool.Config.besideSocket("/tmp/aism/b.sock").url)
    }

    func testAppendAndClaimRefuseSymlinksWithoutTouchingTarget() throws {
        let target = directory.appendingPathComponent("secret-target.txt")
        let original = Data("untouched\n".utf8)
        try original.write(to: target)

        try FileManager.default.createSymbolicLink(at: config.url, withDestinationURL: target)
        XCTAssertFalse(EventSpool.append(Data("injected".utf8), config: config, deadline: budget()))
        XCTAssertEqual(try Data(contentsOf: target), original)

        XCTAssertNil(EventSpool.claimForDraining(config))
        XCTAssertEqual(try Data(contentsOf: target), original)

        try FileManager.default.removeItem(at: config.url)
        XCTAssertTrue(EventSpool.append(Data("pending".utf8), config: config, deadline: budget()))
        try FileManager.default.createSymbolicLink(
            at: config.drainingURL,
            withDestinationURL: target)
        XCTAssertNil(EventSpool.claimForDraining(config))
        XCTAssertEqual(try Data(contentsOf: target), original)
    }

    func testClaimCapsBytesReadBeforeDecoding() throws {
        let capped = EventSpool.Config(url: config.url, maxBytes: 256)
        let oversized = Data(repeating: 0x61, count: 8_192)
        try oversized.write(to: capped.url)

        let claimed = try XCTUnwrap(EventSpool.claimForDraining(capped))
        XCTAssertLessThanOrEqual(
            claimed.count,
            capped.maxBytes + 1,
            "claimForDraining must cap bytes read rather than loading an unbounded file")
    }

    func testSeventeenConcurrentRelayWritersLoseZeroEventsWhenAllWorkerSlotsBusy() async throws {
        final class NullStore: StatePersisting, @unchecked Sendable {
            func loadForWriter() -> MonitorState? { nil }
            func save(_ state: MonitorState) throws {}
        }

        let socketPath = "/tmp/aism-17-\(UUID().uuidString).sock"
        defer { unlink(socketPath) }
        let spool = EventSpool.Config(url: directory.appendingPathComponent("overflow.ndjson"))
        let store = SessionStore(persistence: NullStore())
        let server = EventSocketServer(
            socketPath: socketPath,
            store: store,
            readTimeout: 1.0,
            maxConnectionLifetime: 2.0,
            maxConnections: 16,
            deferValid: { EventSpool.append($0, config: spool, deadline: MonotonicDeadline(budget: 0.2)) })
        try server.start()
        defer { server.stop() }

        // Occupy all 16 worker slots so over-capacity connections are closed unread unless spooled.
        var holders: [Int32] = []
        var sandboxBlocksConnect = false
        for _ in 0..<16 {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { continue }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                socketPath.utf8CString.withUnsafeBytes { src in
                    raw.copyBytes(from: src.prefix(raw.count))
                }
            }
            let size = socklen_t(MemoryLayout<sockaddr_un>.size)
            let rc = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, size) }
            }
            if rc == 0 {
                holders.append(fd)
            } else {
                let err = errno
                close(fd)
                if err == EPERM {
                    sandboxBlocksConnect = true
                    var pair: [Int32] = [-1, -1]
                    if socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 {
                        var one: Int32 = 1
                        setsockopt(
                            pair[0], SOL_SOCKET, SO_NOSIGPIPE, &one,
                            socklen_t(MemoryLayout<Int32>.size))
                        setsockopt(
                            pair[1], SOL_SOCKET, SO_NOSIGPIPE, &one,
                            socklen_t(MemoryLayout<Int32>.size))
                        server.acceptConnectedDescriptorForTesting(pair[1])
                        holders.append(pair[0])
                    }
                }
            }
        }
        try await Task.sleep(nanoseconds: 50_000_000)

        let count = 17
        let usePair = sandboxBlocksConnect
        DispatchQueue.concurrentPerform(iterations: count) { index in
            if usePair {
                let micros = Int64((Date().timeIntervalSince1970 * 1_000_000).rounded())
                let wire = WireEvent(
                    schemaVersion: HookEventMapper.wireSchemaVersion,
                    eventID: "relay-17-\(index)",
                    provider: "claude-code",
                    providerSessionID: "s-\(index)",
                    hookEventName: "UserPromptSubmit",
                    notificationType: nil,
                    cwd: "/tmp/p",
                    tty: nil,
                    parentPID: nil,
                    processTree: [],
                    observedAtMicros: micros)
                var line = try! JSONEncoder().encode(wire)
                line.append(0x0A)
                var pair: [Int32] = [-1, -1]
                var sent = false
                if socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 {
                    var one: Int32 = 1
                    setsockopt(
                        pair[0], SOL_SOCKET, SO_NOSIGPIPE, &one,
                        socklen_t(MemoryLayout<Int32>.size))
                    setsockopt(
                        pair[1], SOL_SOCKET, SO_NOSIGPIPE, &one,
                        socklen_t(MemoryLayout<Int32>.size))
                    server.acceptConnectedDescriptorForTesting(pair[1])
                    sent = SocketClient.sendOverConnectedDescriptor(
                        line, fd: pair[0], deadline: 0.3)
                    close(pair[0])
                }
                if !sent {
                    _ = EventSpool.append(
                        line, config: spool, deadline: MonotonicDeadline(budget: 0.2))
                }
            } else {
                let payload = try! JSONSerialization.data(withJSONObject: [
                    "session_id": "s-\(index)",
                    "cwd": "/tmp/p",
                    "hook_event_name": "UserPromptSubmit",
                ])
                _ = Relay.run(
                    input: payload,
                    socketPath: socketPath,
                    eventID: "relay-17-\(index)",
                    deadline: 0.5,
                    spool: spool)
            }
        }

        for fd in holders { close(fd) }
        await server.shutdown()

        if let spooled = EventSpool.claimForDraining(spool) {
            for line in spooled.split(separator: 0x0A, omittingEmptySubsequences: true) {
                let wire = try JSONDecoder().decode(WireEvent.self, from: Data(line))
                let event = try HookEventMapper.sessionEvent(from: wire, receivedAt: Date())
                await store.apply(event)
            }
            EventSpool.finishDraining(spool)
        }

        let snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.sessions.count, count)
    }
}

final class MonotonicDeadlineTests: XCTestCase {

    func testRemainingShrinksAndNeverGoesNegative() {
        let deadline = MonotonicDeadline(budget: 0.05)
        XCTAssertGreaterThan(deadline.remaining, 0)
        // Deliberately time-based: this test verifies real monotonic expiry,
        // not an asynchronously observable application state.
        Thread.sleep(forTimeInterval: 0.08)
        XCTAssertEqual(deadline.remaining, 0)
        XCTAssertTrue(deadline.isExpired)
    }

    func testCappedRemainingTakesTheSmallerValue() {
        let deadline = MonotonicDeadline(budget: 10)
        XCTAssertEqual(deadline.remaining(cappedTo: 0.25), 0.25, accuracy: 0.01)
        XCTAssertLessThanOrEqual(deadline.remaining(cappedTo: 100), 10)
    }

    func testNegativeBudgetIsTreatedAsExpired() {
        XCTAssertTrue(MonotonicDeadline(budget: -5).isExpired)
    }
}
