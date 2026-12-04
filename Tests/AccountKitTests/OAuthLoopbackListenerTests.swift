import Darwin
import Foundation
import XCTest
import AccountKit

/// The one-shot OAuth callback listener, exercised over real loopback
/// connections (ADR-021 amended decision 4).
final class OAuthLoopbackListenerTests: XCTestCase {
    private let state = "state-1"
    private let neverExpires: @Sendable (TimeInterval) async -> Void = { _ in
        try? await Task.sleep(nanoseconds: 60 * 1_000_000_000)
    }

    private func start() async throws -> OAuthLoopbackHandle {
        try await unwrapAsync(
            await OAuthLoopbackListener.start(expectedState: state, sleep: neverExpires))
    }

    private func request(_ target: String, method: String = "GET") -> Data {
        Data("\(method) \(target) HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n".utf8)
    }

    // MARK: The one request

    func testAValidCallbackEndsTheListenerWithTheCode() async throws {
        let handle = try await start()
        let answer = try exchange(port: handle.port, request("/callback?code=abc-1&state=\(state)"))
        let result = await handle.result()
        XCTAssertEqual(result, .code("abc-1"))
        XCTAssertTrue(answer.hasPrefix("HTTP/1.1 200 OK\r\n"), answer)
        XCTAssertTrue(answer.contains("Anmeldung abgeschlossen. Dieses Fenster kann geschlossen werden."))
    }

    func testASecondConnectionAfterTheCallbackIsRefused() async throws {
        let handle = try await start()
        _ = try exchange(port: handle.port, request("/callback?code=abc&state=\(state)"))
        _ = await handle.result()
        await assertRefused(handle.port)
    }

    func testAWrongPathEndsTheSignInAndNoSecondRequestIsRead() async throws {
        let handle = try await start()
        let waiting = try Connection(port: handle.port)
        let answer = try exchange(port: handle.port, request("/other?code=abc&state=\(state)"))
        await assertResult(handle, .failed(.wrongRequest))
        XCTAssertTrue(answer.hasPrefix("HTTP/1.1 400 Bad Request\r\n"), answer)
        XCTAssertTrue(answer.contains("Anmeldung fehlgeschlagen."))

        // The connection that was open before gets no answer, even for a valid callback.
        try? waiting.write(request("/callback?code=abc&state=\(state)"))
        XCTAssertEqual(waiting.readAll(), "")
        await assertResult(handle, .failed(.wrongRequest))
    }

    func testAStateThatDiffersFromTheStartedOneEndsTheSignIn() async throws {
        let handle = try await start()
        _ = try exchange(port: handle.port, request("/callback?code=abc&state=state-2"))
        await assertResult(handle, .failed(.wrongRequest))
    }

    func testAnotherMethodOnTheCallbackPathEndsTheSignIn() async throws {
        let handle = try await start()
        _ = try exchange(port: handle.port, request("/callback?code=abc&state=\(state)", method: "POST"))
        await assertResult(handle, .failed(.wrongRequest))
    }

    func testAHeadOverEightKiBEndsTheSignIn() async throws {
        let handle = try await start()
        let filler = "X-Fill: " + String(repeating: "a", count: 9_000) + "\r\n"
        let head = "GET /callback?code=abc&state=\(state) HTTP/1.1\r\n\(filler)\r\n"
        // The answer may be lost to a reset: the rest of the head stays unread.
        _ = try? exchange(port: handle.port, Data(head.utf8))
        await assertResult(handle, .failed(.requestTooLarge))
    }

    func testAConnectionThatSendsNothingIsNotTheRequest() async throws {
        let handle = try await start()
        let silent = try Connection(port: handle.port)
        silent.close()
        usleep(100_000)
        _ = try exchange(port: handle.port, request("/callback?code=abc&state=\(state)"))
        await assertResult(handle, .code("abc"))
    }

    func testAHeadThatEndsBeforeItsBlankLineEndsTheSignIn() async throws {
        let handle = try await start()
        let partial = try Connection(port: handle.port)
        try partial.write(Data("GET /callback?code=abc&state=\(state) HTTP/1.1\r\n".utf8))
        partial.close()
        await assertResult(handle, .failed(.incompleteRequest))
        await assertRefused(handle.port)
    }

    func testCancelWhileTheRequestIsReadClosesItsConnection() async throws {
        let handle = try await start()
        let partial = try Connection(port: handle.port)
        defer { partial.close() }
        try partial.write(Data("GET /callback?code=abc".utf8))
        // The first byte claims the connection and stops the listener.
        await assertRefused(handle.port)
        handle.cancel()
        await assertResult(handle, .cancelled)
        let started = Date()
        XCTAssertEqual(partial.readAll(), "")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "the claimed connection is closed, not left to time out")
    }

    // MARK: Ending without a request

    func testTheLifetimeEndsTheSignInAsExpired() async throws {
        let asked = Recorder()
        let handle = try await unwrapAsync(
            await OAuthLoopbackListener.start(
                expectedState: state, sleep: { seconds in await asked.record(seconds) }))
        await assertResult(handle, .expired)
        let recorded = await asked.values
        XCTAssertEqual(recorded, [600])
        XCTAssertEqual(OAuthLoopbackListener.lifetime, 600)
        await assertRefused(handle.port)
    }

    func testCancelEndsTheSignInAndClosesThePort() async throws {
        let handle = try await start()
        handle.cancel()
        await assertResult(handle, .cancelled)
        await assertRefused(handle.port)
    }

    // MARK: Loopback only

    func testTheListenerIsReachableOnlyOn127001() async throws {
        let handle = try await start()
        defer { handle.cancel() }
        XCTAssertGreaterThan(handle.port, 0)
        XCTAssertThrowsError(try Connection(port: handle.port, ipv6Loopback: true))
        XCTAssertNoThrow(try Connection(port: handle.port).close())
    }

    // MARK: Helpers

    private func exchange(port: UInt16, _ data: Data) throws -> String {
        let connection = try Connection(port: port)
        defer { connection.close() }
        try connection.write(data)
        return connection.readAll()
    }

    private func assertResult(
        _ handle: OAuthLoopbackHandle, _ expected: OAuthLoopbackResult,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        let result = await handle.result()
        XCTAssertEqual(result, expected, file: file, line: line)
    }

    private func assertRefused(_ port: UInt16, file: StaticString = #filePath, line: UInt = #line) async {
        let refused = await refusedWithin(seconds: 2, port: port)
        XCTAssertTrue(refused, "the port still accepts connections", file: file, line: line)
    }

    private func refusedWithin(seconds: Double, port: UInt16) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            guard let open = try? Connection(port: port) else { return true }
            open.close()
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return false
    }

    private actor Recorder {
        var values: [TimeInterval] = []
        func record(_ value: TimeInterval) { values.append(value) }
    }

    private func unwrapAsync<T>(
        _ value: @autoclosure () async throws -> T?, file: StaticString = #filePath, line: UInt = #line
    ) async throws -> T {
        let resolved = try await value()
        return try XCTUnwrap(resolved, file: file, line: line)
    }
}

/// A blocking loopback client socket with a read timeout.
private final class Connection {
    private let fd: Int32

    init(port: UInt16, ipv6Loopback: Bool = false) throws {
        fd = socket(ipv6Loopback ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EBADF) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let connected: Int32
        if ipv6Loopback {
            var address = sockaddr_in6()
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = port.bigEndian
            address.sin6_addr = in6addr_loopback
            connected = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        } else {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            connected = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard connected == 0 else {
            Darwin.close(fd)
            throw POSIXError(.ECONNREFUSED)
        }
    }

    func write(_ data: Data) throws {
        let written = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        guard written == data.count else { throw POSIXError(.EPIPE) }
    }

    func readAll() -> String {
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            let count = read(fd, &buffer, buffer.count)
            guard count > 0 else { break }
            response.append(contentsOf: buffer[0..<count])
        }
        return String(decoding: response, as: UTF8.self)
    }

    func close() {
        Darwin.close(fd)
    }
}
