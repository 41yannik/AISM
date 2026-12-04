import Darwin
import DomainCore
import Foundation
import HookContract
import Persistence
import SessionStoreKit
import XCTest
@testable import ServerKit

final class EventSocketServerTests: XCTestCase {

    private final class NullStore: StatePersisting, @unchecked Sendable {
        func loadForWriter() -> MonitorState? { nil }
        func save(_ state: MonitorState) throws {}
    }

    private final class SlowPersistStore: StatePersisting, @unchecked Sendable {
        let delay: TimeInterval
        init(delay: TimeInterval) { self.delay = delay }
        func loadForWriter() -> MonitorState? { nil }
        func save(_ state: MonitorState) throws {
            Thread.sleep(forTimeInterval: delay)
        }
    }

    private final class DeferredLines: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Data] = []

        func append(_ data: Data) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            items.append(data)
            return true
        }

        func snapshot() -> [Data] {
            lock.lock()
            defer { lock.unlock() }
            return items
        }
    }

    private var socketPath: String!
    private var server: EventSocketServer!

    override func setUp() {
        socketPath = "/tmp/aism-esst-\(UUID().uuidString).sock"
    }

    override func tearDown() {
        server?.stop()
        server = nil
        unlink(socketPath)
    }

    private func wireData(
        eventID: String,
        sessionID: String,
        hookEventName: String = "UserPromptSubmit"
    ) -> Data {
        let micros = Int64((Date().timeIntervalSince1970 * 1_000_000).rounded())
        let wire = WireEvent(
            schemaVersion: HookEventMapper.wireSchemaVersion,
            eventID: eventID,
            provider: "claude-code",
            providerSessionID: sessionID,
            hookEventName: hookEventName,
            notificationType: nil,
            cwd: "/tmp/proj",
            tty: nil,
            parentPID: nil,
            processTree: [],
            observedAtMicros: micros)
        return try! JSONEncoder().encode(wire)
    }

    private static func connectOrPair(
        to path: String,
        server: EventSocketServer
    ) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        var noSigpipe: Int32 = 1
        setsockopt(
            fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe,
            socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            path.utf8CString.withUnsafeBytes { source in
                raw.copyBytes(from: source.prefix(raw.count))
            }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, size)
            }
        }
        if connected == 0 {
            return fd
        }
        let connectErrno = errno
        close(fd)
        guard connectErrno == EPERM else { return -1 }
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { return -1 }
        setsockopt(
            pair[0], SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe,
            socklen_t(MemoryLayout<Int32>.size))
        setsockopt(
            pair[1], SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe,
            socklen_t(MemoryLayout<Int32>.size))
        server.acceptConnectedDescriptorForTesting(pair[1])
        return pair[0]
    }

    private static func sendWithDeliveryAck(
        _ line: Data,
        to path: String,
        server: EventSocketServer,
        timeoutMillis: Int32 = 1_500
    ) -> Bool {
        let fd = connectOrPair(to: path, server: server)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var payload = line
        payload.append(0x0A)
        let wroteAll = payload.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < raw.count {
                let written = write(fd, base.advanced(by: offset), raw.count - offset)
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
        guard wroteAll else { return false }
        _ = shutdown(fd, SHUT_WR)

        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&descriptor, 1, timeoutMillis) > 0 else { return false }
        var ack: UInt8 = 0
        let count = read(fd, &ack, 1)
        return count == 1 && ack == EventSocketServer.deliveryAckByte
    }

    func testStopThenShutdownStillAppliesAlreadyEnqueuedEvents() async throws {
        let store = SessionStore(
            persistence: SlowPersistStore(delay: 0.03),
            flushInterval: 0)
        server = EventSocketServer(
            socketPath: socketPath,
            store: store,
            rateLimit: RateLimit(maxEvents: 200, perSeconds: 10))
        try server.start()

        let total = 12
        for index in 0..<total {
            let line = wireData(eventID: "stop-drain-\(index)", sessionID: "s-\(index)")
            let fd = Self.connectOrPair(to: socketPath, server: server)
            XCTAssertGreaterThanOrEqual(fd, 0)
            var payload = line
            payload.append(0x0A)
            _ = payload.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            close(fd)
        }

        let deadline = Date().addingTimeInterval(3)
        while server.diagnosticsSnapshot().enqueued < total, Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(server.diagnosticsSnapshot().enqueued, total)

        server.stop()
        await server.shutdown()

        let diagnostics = server.diagnosticsSnapshot()
        XCTAssertEqual(diagnostics.applied, total)
        let snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.sessions.count, total)
    }

    func testSlowDripPeerIsDisconnectedByTotalConnectionDeadlineAndReleasesSlot() async throws {
        let store = SessionStore(persistence: NullStore())
        server = EventSocketServer(
            socketPath: socketPath,
            store: store,
            readTimeout: 0.25,
            maxConnectionLifetime: 0.35,
            maxConnections: 1)
        try server.start()

        let slowFD = Self.connectOrPair(to: socketPath, server: server)
        XCTAssertGreaterThanOrEqual(slowFD, 0)
        defer { close(slowFD) }

        let dripDone = expectation(description: "slow peer disconnected by total deadline")
        let startedAt = Date()
        DispatchQueue.global(qos: .utility).async {
            var space: UInt8 = 0x20
            for _ in 0..<40 {
                let written = write(slowFD, &space, 1)
                if written <= 0 { break }
                var descriptor = pollfd(fd: slowFD, events: Int16(POLLIN), revents: 0)
                if poll(&descriptor, 1, 50) > 0 {
                    var scratch: UInt8 = 0
                    if read(slowFD, &scratch, 1) <= 0 { break }
                }
            }
            dripDone.fulfill()
        }

        await fulfillment(of: [dripDone], timeout: 2.0)
        XCTAssertLessThan(
            Date().timeIntervalSince(startedAt),
            1.5,
            "total connection deadline must cut off a peer that drips inside readTimeout")

        let valid = wireData(eventID: "after-slow-peer", sessionID: "recovered-slot")
        var delivered = false
        let recoveryDeadline = Date().addingTimeInterval(2.0)
        while !delivered, Date() < recoveryDeadline {
            delivered = Self.sendWithDeliveryAck(
                valid, to: socketPath, server: server, timeoutMillis: 500)
            if !delivered {
                try await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        XCTAssertTrue(delivered, "worker slot must be released for subsequent valid events")
        await server.shutdown()
        let snapshot = await store.snapshot()
        XCTAssertNotNil(snapshot.sessions["claude-code#recovered-slot"])
    }

    func testSeventeenConcurrentWritersLoseZeroEvents() async throws {
        let store = SessionStore(persistence: NullStore())
        let serverSpool = DeferredLines()
        let clientFallbackSpool = DeferredLines()
        server = EventSocketServer(
            socketPath: socketPath,
            store: store,
            readTimeout: 1.0,
            maxConnectionLifetime: 2.0,
            maxConnections: 16,
            deferValid: { serverSpool.append($0) })
        try server.start()

        // Hold all 16 worker slots busy briefly while 17 concurrent writers send events,
        // and also race 17 concurrent writers directly so both paths are exercised.
        let activeServer = server!
        var holders: [Int32] = []
        for _ in 0..<16 {
            let fd = Self.connectOrPair(to: socketPath, server: activeServer)
            if fd >= 0 { holders.append(fd) }
        }
        try await Task.sleep(nanoseconds: 50_000_000)

        let writerCount = 17
        let payloads = (0..<writerCount).map { index in
            wireData(eventID: "burst-\(index)", sessionID: "writer-\(index)")
        }
        let path = socketPath!
        DispatchQueue.concurrentPerform(iterations: writerCount) { index in
            let line = payloads[index]
            if !Self.sendWithDeliveryAck(
                line, to: path, server: activeServer, timeoutMillis: 300)
            {
                _ = clientFallbackSpool.append(line)
            }
        }

        for fd in holders { close(fd) }
        await server.shutdown()

        for line in serverSpool.snapshot() + clientFallbackSpool.snapshot() {
            let wire = try JSONDecoder().decode(WireEvent.self, from: line)
            let event = try HookEventMapper.sessionEvent(from: wire, receivedAt: Date())
            await store.apply(event)
        }

        let snapshot = await store.snapshot()
        XCTAssertEqual(
            snapshot.sessions.count,
            writerCount,
            "every one of the 17 concurrent writers must either apply on the socket or land in the spool")
    }
}
