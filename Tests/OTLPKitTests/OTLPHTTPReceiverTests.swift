import Darwin
import Foundation
import Network
import XCTest
@testable import OTLPKit

final class OTLPHTTPReceiverTests: XCTestCase {
    func testRequiresBearerAndAcceptsOnlyAuthenticatedProtobuf() async throws {
        let token = String(repeating: "t", count: 64)
        let receiver = try startReceiver(
            bearerToken: token,
            sink: { _ in XCTFail("empty protobuf must not emit events") })
        defer { receiver.stop() }

        let unauthorized = try await send(
            port: receiver.port, authorization: "Bearer wrong")
        XCTAssertEqual(unauthorized, 401)

        let accepted = try await send(
            port: receiver.port, authorization: "Bearer \(token)")
        XCTAssertEqual(accepted, 200)

        let diagnostics = receiver.diagnosticsSnapshot()
        XCTAssertEqual(diagnostics.acceptedRequests, 1)
        XCTAssertEqual(diagnostics.rejectedRequests, 1)
        XCTAssertEqual(diagnostics.parserErrors, 0)
        XCTAssertEqual(diagnostics.acceptedEvents, 0)
    }

    /// A port owned by another process must not look like a successful start:
    /// the caller would otherwise write AISM's bearer token into the provider
    /// configuration, pointing it at that foreign process.
    func testStartThrowsWhenPortIsOccupied() throws {
        let (squatter, port) = try occupyEphemeralLoopbackPort()
        defer { squatter.cancel() }

        let receiver = try OTLPHTTPReceiver(
            port: port,
            bearerToken: String(repeating: "t", count: 64),
            sink: { _ in XCTFail("a receiver that never bound must not emit events") })

        XCTAssertThrowsError(try receiver.start(readyTimeout: 3)) { error in
            guard case OTLPReceiverError.bindFailed = error else {
                return XCTFail("expected bindFailed, got \(error)")
            }
        }
    }

    /// Once `start()` returns, the endpoint is live: no retry loop needed.
    func testStartReturnsOnlyWhenTheListenerIsReady() async throws {
        let token = String(repeating: "r", count: 64)
        let receiver = try startReceiver(bearerToken: token, sink: { _ in })
        defer { receiver.stop() }

        var request = URLRequest(url: receiver.endpoint)
        request.httpMethod = "POST"
        request.httpBody = Data()
        request.timeoutInterval = 2
        request.setValue("application/x-protobuf", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("0", forHTTPHeaderField: "Content-Length")

        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual(
            (response as? HTTPURLResponse)?.statusCode, 200,
            "the first attempt must already succeed")
    }

    /// A listener that fails after it was ready has stopped receiving, and
    /// the provider block that points at it must go with it. Before ready the
    /// failure belongs to `start()`, which already throws.
    func testOnlyAFailureAfterReadyIsReportedAsALostListener() {
        let failed = NWListener.State.failed(.posix(.EADDRINUSE))
        let waiting = NWListener.State.waiting(.posix(.ENETDOWN))

        XCTAssertNotNil(OTLPHTTPReceiver.failureAfterReady(failed, wasReady: true))
        XCTAssertNotNil(OTLPHTTPReceiver.failureAfterReady(waiting, wasReady: true))
        XCTAssertNil(OTLPHTTPReceiver.failureAfterReady(failed, wasReady: false))
        XCTAssertNil(OTLPHTTPReceiver.failureAfterReady(.ready, wasReady: true))
        XCTAssertNil(OTLPHTTPReceiver.failureAfterReady(.cancelled, wasReady: true))
    }

    // MARK: Authentication before the body

    func testConstantTimeEqualsAcceptsOnlyTheExactCredential() {
        let expected = "Bearer " + String(repeating: "t", count: 64)
        XCTAssertTrue(OTLPHTTPReceiver.constantTimeEquals(expected, expected))
        XCTAssertTrue(OTLPHTTPReceiver.constantTimeEquals("", ""))
        XCTAssertFalse(OTLPHTTPReceiver.constantTimeEquals("Bearer wrong", expected))
        XCTAssertFalse(OTLPHTTPReceiver.constantTimeEquals("", expected))
        // A mismatch in the first byte and one in the last byte are both
        // rejected; the loop runs over the full length either way.
        XCTAssertFalse(OTLPHTTPReceiver.constantTimeEquals("X" + expected.dropFirst(), expected))
        XCTAssertFalse(OTLPHTTPReceiver.constantTimeEquals(expected.dropLast() + "X", expected))
        // A prefix or an extension of the token is not the token.
        XCTAssertFalse(OTLPHTTPReceiver.constantTimeEquals(String(expected.dropLast()), expected))
        XCTAssertFalse(OTLPHTTPReceiver.constantTimeEquals(expected + "t", expected))
        // Inputs whose length difference is a multiple of 256 must not
        // collide through a truncated length comparison.
        XCTAssertFalse(
            OTLPHTTPReceiver.constantTimeEquals(
                expected + String(repeating: "\u{0}", count: 256), expected))
    }

    /// The headers alone decide: a request with a wrong token that declares a
    /// body far beyond the payload limit is answered 401 without one body
    /// byte being sent. Before, the receiver waited to buffer the whole body
    /// and only then looked at the credential.
    func testUnauthenticatedOversizedRequestIsRejectedFromTheHeaders() throws {
        let receiver = try startReceiver(
            bearerToken: String(repeating: "t", count: 64),
            sink: { _ in XCTFail("a rejected request must not emit events") })
        defer { receiver.stop() }

        let response = try rawExchange(
            port: receiver.port,
            chunks: [
                Data(
                    head(
                        authorization: "Bearer wrong",
                        contentLength: OTLPLogsParser.maximumPayloadBytes * 50
                    ).utf8)
            ])
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 401"), response)
        let diagnostics = receiver.diagnosticsSnapshot()
        XCTAssertEqual(diagnostics.rejectedRequests, 1)
        XCTAssertEqual(diagnostics.lastError, "unauthorized")
    }

    func testAuthenticatedOversizedDeclaredLengthIsRejectedBeforeTheBody() throws {
        let token = String(repeating: "t", count: 64)
        let receiver = try startReceiver(bearerToken: token, sink: { _ in })
        defer { receiver.stop() }

        let response = try rawExchange(
            port: receiver.port,
            chunks: [
                Data(
                    head(
                        authorization: "Bearer \(token)",
                        contentLength: OTLPLogsParser.maximumPayloadBytes + 1
                    ).utf8)
            ])
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 413"), response)
    }

    /// Headers that never end are cut off at the header limit instead of
    /// accumulating up to the payload limit.
    func testEndlessHeadersAreCutOffAtTheHeaderLimit() throws {
        let receiver = try startReceiver(
            bearerToken: String(repeating: "t", count: 64), sink: { _ in })
        defer { receiver.stop() }

        let flood =
            "POST /v1/logs HTTP/1.1\r\nX-Pad: "
            + String(repeating: "a", count: OTLPHTTPReceiver.maximumHeaderBytes * 2)
        // The server may close before reading everything, which resets the
        // connection; the diagnostics are the reliable signal.
        _ = try? rawExchange(port: receiver.port, chunks: [Data(flood.utf8)])
        let deadline = Date().addingTimeInterval(3)
        while receiver.diagnosticsSnapshot().lastError == nil, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertEqual(receiver.diagnosticsSnapshot().lastError, "headers_too_large")
        XCTAssertEqual(receiver.diagnosticsSnapshot().rejectedRequests, 1)
    }

    /// The body is still read once the headers pass, also when it arrives in
    /// a later segment than the headers.
    func testAuthenticatedBodyArrivingAfterTheHeadersIsAccepted() throws {
        let token = String(repeating: "t", count: 64)
        let receiver = try startReceiver(
            bearerToken: token,
            sink: { _ in XCTFail("an empty resource must not emit events") })
        defer { receiver.stop() }

        // ExportLogsServiceRequest { resource_logs: [ResourceLogs {}] }
        let body = Data([0x0A, 0x00])
        let response = try rawExchange(
            port: receiver.port,
            chunks: [
                Data(head(authorization: "Bearer \(token)", contentLength: body.count).utf8),
                body,
            ])
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 200"), response)
        XCTAssertEqual(receiver.diagnosticsSnapshot().acceptedRequests, 1)
    }

    /// Duplicate or conflicting Content-Length headers are ambiguous framing
    /// (RFC 7230 §3.3.2) and are rejected with 400, never last-writer-wins.
    func testDuplicateOrConflictingContentLengthIsRejected() throws {
        let token = String(repeating: "t", count: 64)
        let receiver = try startReceiver(
            bearerToken: token, sink: { _ in XCTFail("ambiguous framing must not emit events") })
        defer { receiver.stop() }

        let prefix =
            "POST /v1/logs HTTP/1.1\r\nHost: 127.0.0.1\r\n"
            + "Content-Type: application/x-protobuf\r\nAuthorization: Bearer \(token)\r\n"
        for lengths in [
            "Content-Length: 2\r\nContent-Length: 0\r\n",
            "Content-Length: 0\r\ncontent-length: 0\r\n",
            "Content-Length: 0, 0\r\n",
            "Content-Length: +0\r\n",
        ] {
            let response = try rawExchange(
                port: receiver.port, chunks: [Data((prefix + lengths + "\r\n").utf8)])
            XCTAssertTrue(response.hasPrefix("HTTP/1.1 400"), "\(lengths): \(response)")
        }
        let diagnostics = receiver.diagnosticsSnapshot()
        XCTAssertEqual(diagnostics.acceptedRequests, 0)
        XCTAssertEqual(diagnostics.rejectedRequests, 4)
    }

    func testAuthenticatedPostWithoutContentLengthGets411() throws {
        let token = String(repeating: "t", count: 64)
        let receiver = try startReceiver(bearerToken: token, sink: { _ in })
        defer { receiver.stop() }

        let request =
            "POST /v1/logs HTTP/1.1\r\nHost: 127.0.0.1\r\n"
            + "Content-Type: application/x-protobuf\r\nAuthorization: Bearer \(token)\r\n\r\n"
        let response = try rawExchange(port: receiver.port, chunks: [Data(request.utf8)])
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 411"), response)
        XCTAssertEqual(receiver.diagnosticsSnapshot().lastError, "length_required")
    }

    // MARK: Pre-auth limits (audit lead 7)

    private let limitToken = String(repeating: "l", count: 64)

    /// Past `maxConnections`, with every slot past its headers, a new
    /// connection is closed on arrival, before a byte is read, and counted as
    /// dropped for capacity.
    func testAConnectionPastTheCapacityIsClosedAtOnceWhenEverySlotIsDecided() throws {
        let receiver = try startReceiver(
            bearerToken: limitToken, sink: { _ in }, maxConnections: 2)
        defer { receiver.stop() }
        let stalledHead = Data(head(authorization: "Bearer \(limitToken)", contentLength: 10).utf8)
        let first = try connectRaw(port: receiver.port)
        defer { close(first) }
        try write(stalledHead, to: first)
        let second = try connectRaw(port: receiver.port)
        defer { close(second) }
        try write(stalledHead, to: second)
        waitUntil {
            receiver.activeConnectionCount == 2 && receiver.undecidedConnectionCount == 0
        }

        let third = try connectRaw(port: receiver.port)
        defer { close(third) }
        let started = Date()
        XCTAssertTrue(readUntilClosed(third).closedByServer)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertEqual(receiver.diagnosticsSnapshot().droppedCapacity, 1)
        XCTAssertEqual(receiver.activeConnectionCount, 2)
    }

    /// A full table of connections that never sent their headers does not
    /// lock the exporter out: the oldest of them gives its slot to the
    /// newcomer, which gets its answer.
    func testAFullTableGivesTheOldestUndecidedSlotToANewcomer() throws {
        let receiver = try startReceiver(
            bearerToken: limitToken, sink: { _ in }, maxConnections: 2)
        defer { receiver.stop() }
        let first = try connectRaw(port: receiver.port)
        defer { close(first) }
        waitUntil { receiver.activeConnectionCount == 1 }
        let second = try connectRaw(port: receiver.port)
        defer { close(second) }
        waitUntil { receiver.activeConnectionCount == 2 }

        let response = try rawExchange(
            port: receiver.port,
            chunks: [Data(head(authorization: "Bearer \(limitToken)", contentLength: 0).utf8)])
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 200"), response)
        XCTAssertTrue(readUntilClosed(first).closedByServer, "the oldest idle connection gives way")
        waitUntil { receiver.activeConnectionCount == 1 }
        let diagnostics = receiver.diagnosticsSnapshot()
        XCTAssertEqual(diagnostics.droppedCapacity, 1)
        XCTAssertEqual(diagnostics.acceptedRequests, 1)
        XCTAssertEqual(diagnostics.rejectedRequests, 0)
    }

    /// A connection that never finishes its headers is closed at the header
    /// deadline, and its slot serves the next request.
    func testAnIdleConnectionIsClosedAtTheHeaderDeadlineAndFreesItsSlot() throws {
        let receiver = try startReceiver(
            bearerToken: limitToken, sink: { _ in }, maxConnections: 1, headerDeadline: 0.3)
        defer { receiver.stop() }
        let idle = try connectRaw(port: receiver.port)
        let started = Date()
        XCTAssertTrue(readUntilClosed(idle).closedByServer)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        close(idle)
        waitUntil { receiver.activeConnectionCount == 0 }

        let response = try rawExchange(
            port: receiver.port,
            chunks: [Data(head(authorization: "Bearer \(limitToken)", contentLength: 0).utf8)])
        XCTAssertTrue(response.hasPrefix("HTTP/1.1 200"), response)
        let diagnostics = receiver.diagnosticsSnapshot()
        XCTAssertEqual(diagnostics.droppedCapacity, 0)
        XCTAssertEqual(
            diagnostics.rejectedRequests, 1,
            "the receive that the cancel completes must not count the timeout again")
    }

    /// Headers that arrive in time stop the header deadline: a body sent
    /// after it, still within the total deadline, gets an answer.
    func testTheHeaderDeadlineStaysQuietOnceTheHeadersAreDecided() throws {
        let receiver = try startReceiver(
            bearerToken: limitToken, sink: { _ in }, headerDeadline: 0.3,
            connectionDeadline: 5)
        defer { receiver.stop() }
        let fd = try connectRaw(port: receiver.port)
        defer { close(fd) }
        try write(Data(head(authorization: "Bearer \(limitToken)", contentLength: 2).utf8), to: fd)
        usleep(600_000)
        try write(Data([0x0A, 0x00]), to: fd)

        let answer = readUntilClosed(fd)
        XCTAssertTrue(answer.response.hasPrefix("HTTP/1.1 "), answer.response)
        XCTAssertNotEqual(receiver.diagnosticsSnapshot().lastError, "header_timeout")
    }

    /// Accepted headers whose declared body never arrives: the total deadline
    /// closes the connection.
    func testAStalledBodyIsClosedAtTheConnectionDeadline() throws {
        let receiver = try startReceiver(
            bearerToken: limitToken, sink: { _ in }, connectionDeadline: 0.5)
        defer { receiver.stop() }
        let fd = try connectRaw(port: receiver.port)
        defer { close(fd) }
        try write(Data(head(authorization: "Bearer \(limitToken)", contentLength: 10).utf8), to: fd)

        let started = Date()
        XCTAssertTrue(readUntilClosed(fd).closedByServer)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2.5)
        usleep(300_000)
        let diagnostics = receiver.diagnosticsSnapshot()
        XCTAssertEqual(diagnostics.rejectedRequests, 1)
        XCTAssertEqual(diagnostics.lastError, "connection_timeout")
    }

    /// A request that authenticated before `stop()` must not finish after it:
    /// the token is already invalidated then, and its records would reach the
    /// ingestion path of a receiver that is gone.
    func testStopClosesAnAuthenticatedRequestStillInFlight() throws {
        let receiver = try startReceiver(bearerToken: limitToken, sink: { _ in })
        let fd = try connectRaw(port: receiver.port)
        defer { close(fd) }
        try write(Data(head(authorization: "Bearer \(limitToken)", contentLength: 2).utf8), to: fd)
        waitUntil { receiver.activeConnectionCount == 1 && receiver.undecidedConnectionCount == 0 }

        receiver.stop()
        XCTAssertEqual(receiver.activeConnectionCount, 0)
        try? write(Data([0x0A, 0x00]), to: fd)

        let answer = readUntilClosed(fd)
        XCTAssertTrue(answer.closedByServer)
        XCTAssertFalse(answer.response.hasPrefix("HTTP/1.1"), answer.response)
        let diagnostics = receiver.diagnosticsSnapshot()
        XCTAssertEqual(diagnostics.acceptedRequests + diagnostics.parserErrors, 0)
    }

    /// Pin: the header scan resumes where the previous one stopped, so a
    /// terminator split across two segments is still found, down to a cut
    /// that leaves only its last byte for the second segment.
    func testAHeaderTerminatorSplitAcrossSegmentsIsFound() throws {
        let receiver = try startReceiver(bearerToken: limitToken, sink: { _ in })
        defer { receiver.stop() }
        let request = head(authorization: "Bearer \(limitToken)", contentLength: 0)
        for back in 1...3 {
            let cut = request.index(request.endIndex, offsetBy: -back)
            let response = try rawExchange(
                port: receiver.port,
                chunks: [Data(request[..<cut].utf8), Data(request[cut...].utf8)])
            XCTAssertTrue(response.hasPrefix("HTTP/1.1 200"), "cut \(back): \(response)")
        }
    }

    private func head(authorization: String, contentLength: Int) -> String {
        "POST /v1/logs HTTP/1.1\r\nHost: 127.0.0.1\r\n"
            + "Content-Type: application/x-protobuf\r\n"
            + "Authorization: \(authorization)\r\n"
            + "Content-Length: \(contentLength)\r\n\r\n"
    }

    /// Writes each chunk on a plain loopback socket (pausing between chunks
    /// so they arrive as separate segments) and returns everything the server
    /// answers until it closes or three seconds pass.
    private func rawExchange(port: UInt16, chunks: [Data]) throws -> String {
        let fd = try connectRaw(port: port)
        defer { close(fd) }
        for (index, chunk) in chunks.enumerated() {
            if index > 0 { usleep(100_000) }
            try write(chunk, to: fd)
        }
        return readUntilClosed(fd).response
    }

    /// A plain loopback connection with a three-second receive timeout; the
    /// caller closes it.
    private func connectRaw(port: UInt16) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else {
            close(fd)
            throw POSIXError(.ECONNREFUSED)
        }
        return fd
    }

    private func write(_ chunk: Data, to fd: Int32) throws {
        let written = chunk.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        guard written == chunk.count else { throw POSIXError(.EPIPE) }
    }

    /// Reads until the server closes the connection or the receive timeout
    /// passes; `closedByServer` is false only for the timeout.
    private func readUntilClosed(_ fd: Int32) -> (response: String, closedByServer: Bool) {
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        var closedByServer = false
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                response.append(contentsOf: buffer[0..<count])
                continue
            }
            closedByServer = count == 0 || errno == ECONNRESET
            break
        }
        return (String(decoding: response, as: UTF8.self), closedByServer)
    }

    private func waitUntil(
        _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) {
        let deadline = Date().addingTimeInterval(2)
        while !condition(), Date() < deadline { usleep(10_000) }
        XCTAssertTrue(condition(), "condition not reached within 2 s", file: file, line: line)
    }

    /// Reserves the port and reads its assigned value from the same live
    /// listener. Unlike probing a port and closing the probe first, this has no
    /// window in which another test or runner service can claim the port.
    private func occupyEphemeralLoopbackPort() throws -> (NWListener, UInt16) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(
            host: NWEndpoint.Host("127.0.0.1"),
            port: .any)
        let listener = try NWListener(using: parameters)
        let ready = expectation(description: "squatter listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.newConnectionHandler = { $0.cancel() }
        listener.start(queue: .global())
        wait(for: [ready], timeout: 5)
        let port = try XCTUnwrap(listener.port?.rawValue)
        XCTAssertNotEqual(port, 0)
        return (listener, port)
    }

    /// A free-port probe is necessarily racy because the probe socket must be
    /// closed before `OTLPHTTPReceiver` can bind. Retry only that environmental
    /// collision; the occupied-port test above still verifies fail-closed
    /// product behavior for a specific configured port.
    private func startReceiver(
        bearerToken: String,
        sink: @escaping OTLPHTTPReceiver.EventSink,
        maxConnections: Int = 16,
        headerDeadline: TimeInterval = 5,
        connectionDeadline: TimeInterval = 15
    ) throws -> OTLPHTTPReceiver {
        var lastBindFailure: OTLPReceiverError?
        for _ in 0..<20 {
            let receiver = try OTLPHTTPReceiver(
                port: try unusedLoopbackPort(),
                bearerToken: bearerToken,
                sink: sink,
                maxConnections: maxConnections,
                headerDeadline: headerDeadline,
                connectionDeadline: connectionDeadline)
            do {
                try receiver.start()
                return receiver
            } catch let error as OTLPReceiverError {
                guard case .bindFailed = error else { throw error }
                lastBindFailure = error
            }
        }
        throw lastBindFailure
            ?? OTLPReceiverError.bindFailed("no ephemeral test port available")
    }

    private func send(
        port: UInt16,
        authorization: String
    ) async throws -> Int {
        // nosemgrep: aism-force-unwrap-external-input -- port is a UInt16 chosen by the test; digits only, the literal always parses
        let url = URL(string: "http://127.0.0.1:\(port)/v1/logs")!
        var lastError: Error?
        for _ in 0..<20 {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = Data()
            request.timeoutInterval = 1
            request.setValue("application/x-protobuf", forHTTPHeaderField: "Content-Type")
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
            request.setValue("0", forHTTPHeaderField: "Content-Length")
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                return try XCTUnwrap((response as? HTTPURLResponse)?.statusCode)
            } catch {
                lastError = error
                try await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        throw try XCTUnwrap(lastError)
    }

    private func unusedLoopbackPort() throws -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let resolved = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &size)
            }
        }
        XCTAssertEqual(resolved, 0)
        return UInt16(bigEndian: address.sin_port)
    }
}
