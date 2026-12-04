import XCTest
import DomainCore
import Persistence
import SessionStoreKit
@testable import ServerKit

/// Guards for the accept-path ownership rule: an accepted connection owns the
/// server until its descriptor is closed and it has left the shutdown barrier.
///
/// None of these is a red-before-green proof, and the plan says so explicitly.
/// The defect is a narrow race between `connectionGroup.enter()` and the moment
/// the worker block unwraps `self`; triggering it deterministically would need a
/// production seam that exists only to be stopped by a test. These tests are
/// regression guards for the state after the fix.
final class ConnectionOwnershipTests: XCTestCase {

    private final class NullStore: StatePersisting, @unchecked Sendable {
        func loadForWriter() -> MonitorState? { nil }
        func save(_ state: MonitorState) throws {}
    }

    private func freshSocketPath() -> String {
        "/tmp/aism-own-\(UUID().uuidString).sock"
    }

    /// Lowest free descriptor number, which the kernel hands out for `dup`.
    /// Comparing it before and after a loop shows descriptor growth without a
    /// dependency on libproc.
    private func descriptorWatermark() -> Int32 {
        let probe = dup(1)
        if probe >= 0 { close(probe) }
        return probe
    }

    private func connect(to path: String) -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }
        // Without this a write to a peer that closed first raises SIGPIPE and
        // takes the whole test process down instead of returning an error.
        var noSigpipe: Int32 = 1
        setsockopt(
            fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe,
            socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            path.utf8CString.withUnsafeBytes { src in
                raw.copyBytes(from: src.prefix(raw.count))
            }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, size)
            }
        }
        if connected != 0 {
            close(fd)
            return -1
        }
        return fd
    }

    func testRepeatedAbandonedServersDoNotLeakClientDescriptors() throws {
        let before = descriptorWatermark()

        for _ in 0..<32 {
            let path = freshSocketPath()
            var server: EventSocketServer? = EventSocketServer(
                socketPath: path,
                store: SessionStore(persistence: NullStore()),
                readTimeout: 2.0,
                maxConnections: 1)
            try server?.start()

            let client = connect(to: path)
            // Drop the last strong reference while the connection is in flight.
            server?.stop()
            server = nil
            // Close the client only now, so the connection really was open
            // while the server was abandoned, and the test's own descriptors do
            // not enter the measurement below. An earlier version kept all 32
            // open until the end and therefore measured itself: isolated it
            // passed, in the full suite it reported a 36-descriptor "leak".
            if client >= 0 { close(client) }
        }

        let after = descriptorWatermark()
        XCTAssertLessThan(
            after, before + 8,
            "server-side descriptors leaked per abandoned server "
                + "(before \(before), after \(after))")
    }

    /// The `runState = .stopping` half of the fix has **no deterministic test**,
    /// and this one does not pretend otherwise.
    ///
    /// What it would have to observe is an accept handler that was already
    /// queued when `stop()` ran now taking the refusal branch instead of
    /// `enter()`. That branch increments no counter, and whether the handler
    /// runs before or after `stop()` is exactly the race the fix closes, so any
    /// assertion about a single connection measures scheduling luck. An earlier
    /// draft of this test asserted that a connection stays served after
    /// `stop()`; it killed the test process with SIGPIPE about as often as it
    /// passed. That half of the fix is therefore argued from the source, in the
    /// commit body, and not backed by a test.
    ///
    /// What is left to guard is the property the change must not break: stop()
    /// followed by shutdown() returns promptly and leaves no socket behind.
    func testStopFollowedByShutdownReturnsPromptlyAndUnlinks() async throws {
        let path = freshSocketPath()
        let server = EventSocketServer(
            socketPath: path,
            store: SessionStore(persistence: NullStore()),
            readTimeout: 0.5)
        try server.start()

        let client = connect(to: path)
        defer { if client >= 0 { close(client) } }

        server.stop()
        let finished = expectation(description: "shutdown after stop returned")
        Task {
            await server.shutdown()
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 5)

        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testShutdownReturnsWithinBudgetWithAnOpenConnection() async throws {
        let path = freshSocketPath()
        let server = EventSocketServer(
            socketPath: path,
            store: SessionStore(persistence: NullStore()),
            readTimeout: 0.5)
        try server.start()

        // Open and silent: the worker sits in read() until SO_RCVTIMEO fires.
        let client = connect(to: path)
        XCTAssertGreaterThanOrEqual(client, 0)
        defer { if client >= 0 { close(client) } }

        let finished = expectation(description: "shutdown returned")
        Task {
            await server.shutdown()
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 5)

        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    /// After the ownership change the server outlives its last external
    /// reference until the worker is done, so the socket file must still be
    /// gone once that worker returns.
    func testAbandonedServerStillUnlinksItsSocketPath() throws {
        let path = freshSocketPath()
        var server: EventSocketServer? = EventSocketServer(
            socketPath: path,
            store: SessionStore(persistence: NullStore()),
            readTimeout: 0.5)
        try server?.start()
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))

        server?.stop()
        server = nil

        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }
}
