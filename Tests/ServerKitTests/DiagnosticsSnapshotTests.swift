import XCTest
import DomainCore
import HookContract
import Persistence
import SessionStoreKit
@testable import ServerKit

/// `diagnosticsSnapshot()` is read from the main actor to refresh the health
/// view, and it used to enter the socket queue to do so. Anything slow on that
/// queue, spool I/O in particular, therefore blocked the UI thread for as long
/// as it took.
final class DiagnosticsSnapshotTests: XCTestCase {

    private final class NullStore: StatePersisting, @unchecked Sendable {
        func loadForWriter() -> MonitorState? { nil }
        func save(_ state: MonitorState) throws {}
    }

    private var socketPath: String!
    private var server: EventSocketServer!

    override func setUp() {
        socketPath = "/tmp/aism-diag-\(UUID().uuidString).sock"
    }

    override func tearDown() {
        server?.stop()
        server = nil
    }

    private func wireLine() -> Data {
        let wire = WireEvent(
            schemaVersion: 2, eventID: UUID().uuidString, provider: "claude-code",
            providerSessionID: "sess-diag", hookEventName: "UserPromptSubmit",
            notificationType: nil, cwd: "/tmp/proj", tty: nil, parentPID: nil,
            processTree: [],
            observedAtMicros: Int64(Date().timeIntervalSince1970 * 1_000_000))
        return try! JSONEncoder().encode(wire)
    }

    @discardableResult
    private func send(_ data: Data) -> Bool {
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
            socketPath.utf8CString.withUnsafeBytes { src in
                raw.copyBytes(from: src.prefix(raw.count))
            }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, size)
            }
        }
        guard connected == 0 else { return false }
        var line = data
        line.append(0x0A)
        return line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } > 0
    }

    private func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func testDiagnosticsSnapshotDoesNotBlockOnSlowDeferValid() async throws {
        let entered = DispatchSemaphore(value: 0)
        server = EventSocketServer(
            socketPath: socketPath,
            store: SessionStore(persistence: NullStore()),
            rateLimit: RateLimit(maxEvents: 1, perSeconds: 10),
            deferValid: { _ in
                entered.signal()
                // A fixed sleep, not a semaphore the measuring thread would have
                // to release: under the old code that thread sits in queue.sync
                // and would deadlock instead of reporting a slow snapshot.
                Thread.sleep(forTimeInterval: 0.5)
                return true
            })
        try server.start()

        send(wireLine())  // inside the budget
        send(wireLine())  // over it, reaches deferValid
        XCTAssertEqual(entered.wait(timeout: .now() + 3), .success)

        let start = DispatchTime.now().uptimeNanoseconds
        _ = server.diagnosticsSnapshot()
        let elapsedMilliseconds =
            Double(
                DispatchTime.now().uptimeNanoseconds - start) / 1_000_000

        XCTAssertLessThan(
            elapsedMilliseconds, 50,
            "the snapshot waited on the socket queue (\(elapsedMilliseconds) ms)")

        // Let the sleeping worker finish before tearDown.
        await waitUntil { self.server.diagnosticsSnapshot().deferred == 1 }
    }

    /// A net, not a proof: the one new risk in publishing a copy is a forgotten
    /// publish at some mutation site, which would freeze a counter and show a
    /// falsely calm state. These two fields were not covered anywhere else.
    func testSnapshotSurfacesLinesReadAndLastEventAt() async throws {
        server = EventSocketServer(
            socketPath: socketPath,
            store: SessionStore(persistence: NullStore()))
        try server.start()
        let before = Date()

        send(wireLine())
        await waitUntil { self.server.diagnosticsSnapshot().linesRead == 1 }

        let diagnostics = server.diagnosticsSnapshot()
        XCTAssertEqual(diagnostics.linesRead, 1)
        XCTAssertNotNil(diagnostics.lastEventAt)
        XCTAssertGreaterThanOrEqual(diagnostics.lastEventAt ?? .distantPast, before)
    }

    /// Guards the refusal counters specifically, because they mutate outside the
    /// main processLine path and are the easiest publish to forget.
    func testSnapshotSurfacesCapacityRefusals() async throws {
        server = EventSocketServer(
            socketPath: socketPath,
            store: SessionStore(persistence: NullStore()),
            rateLimit: RateLimit(maxEvents: 1, perSeconds: 10))
        try server.start()

        for _ in 0..<12 { send(wireLine()) }

        await waitUntil { self.server.diagnosticsSnapshot().droppedCapacity > 0 }
        XCTAssertGreaterThan(server.diagnosticsSnapshot().droppedCapacity, 0)
        XCTAssertNotNil(server.diagnosticsSnapshot().lastError)
    }
}
