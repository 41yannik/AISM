import Foundation
import Network
import DomainCore

public struct OTLPReceiverDiagnostics: Equatable, Sendable {
    public var acceptedRequests: Int
    public var rejectedRequests: Int
    public var parserErrors: Int
    public var acceptedEvents: Int
    /// Connections closed because `maxConnections` were open: the oldest one
    /// still waiting for its headers, or the newcomer when every slot is past
    /// its headers.
    public var droppedCapacity: Int
    public var lastSuccessfulObservation: Date?
    public var lastError: String?

    public init(
        acceptedRequests: Int = 0,
        rejectedRequests: Int = 0,
        parserErrors: Int = 0,
        acceptedEvents: Int = 0,
        droppedCapacity: Int = 0,
        lastSuccessfulObservation: Date? = nil,
        lastError: String? = nil
    ) {
        self.acceptedRequests = acceptedRequests
        self.rejectedRequests = rejectedRequests
        self.parserErrors = parserErrors
        self.acceptedEvents = acceptedEvents
        self.droppedCapacity = droppedCapacity
        self.lastSuccessfulObservation = lastSuccessfulObservation
        self.lastError = lastError
    }
}

public enum OTLPReceiverError: Error, Equatable {
    case invalidPort
    case emptyToken
    /// The loopback port could not be bound, most commonly because another
    /// local process already owns it.
    case bindFailed(String)
    case startTimeout
}

/// One-shot, thread-safe result of the listener's first terminal state.
private final class OTLPStartOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var resolved = false
    private var value: OTLPReceiverError?

    /// Records the first outcome and reports whether this call was the one
    /// that settled it, so the semaphore is signalled exactly once.
    func resolve(_ failure: OTLPReceiverError?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !resolved else { return false }
        resolved = true
        value = failure
        return true
    }

    var failure: OTLPReceiverError? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Whether the listener reached ready, and whether its later loss was already
/// reported, so the failure handler runs at most once.
private final class OTLPListenerLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var ready = false
    private var reported = false

    var wasReady: Bool {
        lock.lock()
        defer { lock.unlock() }
        return ready
    }

    func markReady() {
        lock.lock()
        defer { lock.unlock() }
        ready = true
    }

    func claimFailureReport() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !reported else { return false }
        reported = true
        return true
    }
}

/// Loopback-only OTLP/HTTP protobuf endpoint. It accepts one POST per
/// connection and returns an empty ExportLogsServiceResponse.
public final class OTLPHTTPReceiver: @unchecked Sendable {
    public typealias EventSink = @Sendable ([SessionEvent]) async -> Void
    /// Called on the receiver's queue, at most once, when the listener fails
    /// after it was ready. The caller then has to withdraw the endpoint it
    /// handed to providers.
    public typealias FailureHandler = @Sendable (String) -> Void

    public let port: UInt16
    private let token: String
    private let sink: EventSink
    private let onFailure: FailureHandler?
    private let queue = DispatchQueue(label: "de.yannik.aism.otlp")
    private let lock = NSLock()
    private var listener: NWListener?
    private var diagnostics = OTLPReceiverDiagnostics()
    /// Pre-auth limits: a local process without the token could otherwise
    /// hold any number of connections open, each idle for as long as it likes.
    private let maxConnections: Int
    private let headerDeadline: TimeInterval
    private let connectionDeadline: TimeInterval
    /// Open connections by serial number, with whether their headers were
    /// decided. Touched only on `queue`; a serial number is never reused, so a
    /// late deadline cannot hit a newer connection. The table holds each
    /// connection, so its deadlines always find it and free the slot.
    private var openConnections: [UInt64: OpenConnection] = [:]

    private struct OpenConnection {
        /// The connection's own `cancel`; holding it keeps the connection.
        let cancel: () -> Void
        var decided: Bool
    }
    private var nextConnectionID: UInt64 = 0
    /// Set by `stop()` on `queue`; a connection the cancelled listener still
    /// delivers afterwards is closed at once.
    private var stopped = false

    public init(
        port: UInt16,
        bearerToken: String,
        sink: @escaping EventSink,
        onFailure: FailureHandler? = nil,
        maxConnections: Int = 16,
        headerDeadline: TimeInterval = 5,
        connectionDeadline: TimeInterval = 15
    ) throws {
        guard port > 0 else { throw OTLPReceiverError.invalidPort }
        guard !bearerToken.isEmpty else { throw OTLPReceiverError.emptyToken }
        self.port = port
        self.token = bearerToken
        self.sink = sink
        self.onFailure = onFailure
        self.maxConnections = max(1, maxConnections)
        self.headerDeadline = headerDeadline
        self.connectionDeadline = connectionDeadline
    }

    public var endpoint: URL {
        // nosemgrep: aism-force-unwrap-external-input -- port is a UInt16 guarded > 0 in init; the interpolation yields decimal digits only, so this fixed loopback literal always parses
        URL(string: "http://127.0.0.1:\(port)/v1/logs")!
    }

    /// Binds the loopback port and returns only once the listener is actually
    /// ready. `NWListener` binds asynchronously, so without this wait a port
    /// already owned by a foreign process would look like a successful start.
    /// The caller would then hand that process AISM's bearer token by writing
    /// it into the provider configuration.
    public func start(readyTimeout: TimeInterval = 2) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(
            host: NWEndpoint.Host("127.0.0.1"),
            port: NWEndpoint.Port(rawValue: port)!)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        let settled = DispatchSemaphore(value: 0)
        let outcome = OTLPStartOutcome()
        let onFailure = self.onFailure
        let lifetime = OTLPListenerLifetime()
        listener.stateUpdateHandler = { [weak self] state in
            if let reason = Self.failureAfterReady(state, wasReady: lifetime.wasReady) {
                self?.mutateDiagnostics { $0.lastError = reason }
                if lifetime.claimFailureReport() { onFailure?(reason) }
                return
            }
            switch state {
            case .ready:
                if outcome.resolve(nil) {
                    lifetime.markReady()
                    settled.signal()
                }
            case .failed(let error), .waiting(let error):
                self?.mutateDiagnostics { $0.lastError = String(describing: error) }
                if outcome.resolve(.bindFailed(String(describing: error))) {
                    settled.signal()
                }
            case .cancelled:
                if outcome.resolve(.startTimeout) { settled.signal() }
            default:
                break
            }
        }
        self.listener = listener
        listener.start(queue: queue)
        if settled.wait(timeout: .now() + readyTimeout) == .timedOut {
            _ = outcome.resolve(.startTimeout)
        }
        if let failure = outcome.failure {
            listener.cancel()
            self.listener = nil
            throw failure
        }
    }

    /// Decides whether a state change means a listener that was serving has
    /// stopped. Before ready a failure belongs to `start()`, which throws, and
    /// a cancel is the caller's own `stop()`.
    static func failureAfterReady(_ state: NWListener.State, wasReady: Bool) -> String? {
        guard wasReady else { return nil }
        switch state {
        case .failed(let error), .waiting(let error):
            return String(describing: error)
        default:
            return nil
        }
    }

    /// Stops accepting and closes every open connection before it returns, so
    /// no request is read after the caller invalidated the token. A request
    /// whose body had fully arrived before may still finish its sink call.
    /// Never called from `queue`, which the precondition enforces.
    public func stop() {
        dispatchPrecondition(condition: .notOnQueue(queue))
        listener?.cancel()
        listener = nil
        queue.sync {
            stopped = true
            for open in openConnections.values { open.cancel() }
            openConnections.removeAll()
        }
    }

    /// For tests; never called from `queue`.
    var activeConnectionCount: Int { queue.sync { openConnections.count } }

    /// For tests; never called from `queue`.
    var undecidedConnectionCount: Int { queue.sync { openConnections.values.filter { !$0.decided }.count } }

    public func diagnosticsSnapshot() -> OTLPReceiverDiagnostics {
        lock.lock()
        defer { lock.unlock() }
        return diagnostics
    }

    /// Upper bound for the request line plus headers. A real exporter sends a
    /// few hundred bytes; anything beyond this is rejected before a body byte
    /// is read.
    static let maximumHeaderBytes = 16 * 1_024

    /// Runs on `queue`, where the listener delivers new connections.
    private func accept(_ connection: NWConnection) {
        guard !stopped else {
            connection.cancel()
            return
        }
        if openConnections.count >= maxConnections {
            mutateDiagnostics { $0.droppedCapacity += 1 }
            // A holder that never sent its headers gives way, so idle
            // connections without the token cannot lock the exporter out.
            // Its receive completion finds the slot gone and stays quiet.
            guard
                let oldest = openConnections.filter({ !$0.value.decided }).keys.min(),
                let evicted = openConnections.removeValue(forKey: oldest)
            else {
                connection.cancel()
                return
            }
            evicted.cancel()
        }
        let id = nextConnectionID
        nextConnectionID &+= 1
        openConnections[id] = OpenConnection(cancel: connection.cancel, decided: false)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                self?.openConnections[id] = nil
            default:
                break
            }
        }
        queue.asyncAfter(deadline: .now() + headerDeadline) { [weak self] in
            guard let self, self.openConnections[id]?.decided == false else { return }
            self.expire(id: id, reason: "header_timeout")
        }
        queue.asyncAfter(deadline: .now() + connectionDeadline) { [weak self] in
            self?.expire(id: id, reason: "connection_timeout")
        }
        connection.start(queue: queue)
        receiveHead(connection, id: id, accumulated: Data(), scanned: 0)
    }

    /// Closes a connection that overran a deadline, without an answer. The
    /// slot is freed here, so the receive that the cancel completes with an
    /// error finds it gone and neither counts the connection again nor
    /// replaces the timeout reason.
    private func expire(id: UInt64, reason: String) {
        guard let open = openConnections.removeValue(forKey: id) else { return }
        mutateDiagnostics {
            $0.rejectedRequests += 1
            $0.lastError = reason
        }
        open.cancel()
    }

    /// Reads only up to the end of the headers, never more than
    /// `maximumHeaderBytes`. Method, path, credentials, content type and
    /// declared length are all decided from the headers, so an unauthenticated
    /// or oversized request is answered without its body ever being buffered.
    private func receiveHead(_ connection: NWConnection, id: UInt64, accumulated: Data, scanned: Int) {
        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: max(1, Self.maximumHeaderBytes - accumulated.count)
        ) { [weak self] data, _, isComplete, error in
            guard let self, self.openConnections[id] != nil else {
                connection.cancel()
                return
            }
            var buffer = accumulated
            if let data { buffer.append(data) }
            let parsed = HTTPRequestHead.parse(buffer, resumingAt: scanned)
            if parsed.isDecided { self.openConnections[id]?.decided = true }
            switch parsed {
            case .complete(let head, let bodyPrefix):
                self.handle(head, bodyPrefix: bodyPrefix, connection: connection, id: id)
            case .malformed:
                self.reject(connection, status: 400, reason: "malformed_request")
            case .incomplete:
                if buffer.count >= Self.maximumHeaderBytes {
                    self.reject(connection, status: 431, reason: "headers_too_large")
                } else if isComplete || error != nil {
                    self.reject(connection, status: 400, reason: "malformed_request")
                } else {
                    self.receiveHead(
                        connection, id: id, accumulated: buffer, scanned: buffer.count)
                }
            }
        }
    }

    /// Runs only after `handle` accepted the headers; reads exactly the
    /// declared, already bounded length.
    private func receiveBody(_ connection: NWConnection, id: UInt64, body: Data, length: Int) {
        guard body.count < length else {
            processBody(Data(body.prefix(length)), connection: connection)
            return
        }
        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: min(64 * 1_024, length - body.count)
        ) { [weak self] data, _, isComplete, error in
            guard let self, self.openConnections[id] != nil else {
                connection.cancel()
                return
            }
            var buffer = body
            if let data { buffer.append(data) }
            if buffer.count >= length {
                self.processBody(Data(buffer.prefix(length)), connection: connection)
            } else if isComplete || error != nil {
                self.reject(connection, status: 400, reason: "malformed_request")
            } else {
                self.receiveBody(connection, id: id, body: buffer, length: length)
            }
        }
    }

    private func handle(_ head: HTTPRequestHead, bodyPrefix: Data, connection: NWConnection, id: UInt64) {
        guard head.method == "POST", head.path == "/v1/logs" else {
            reject(connection, status: 404, reason: "unsupported_path")
            return
        }
        guard Self.constantTimeEquals(head.headers["authorization"] ?? "", "Bearer \(token)") else {
            reject(connection, status: 401, reason: "unauthorized")
            return
        }
        let contentType = head.headers["content-type"]?
            .split(separator: ";").first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard
            contentType == "application/x-protobuf"
                || contentType == "application/protobuf"
        else {
            reject(connection, status: 415, reason: "unsupported_content_type")
            return
        }
        guard let lengthText = head.headers["content-length"] else {
            reject(connection, status: 411, reason: "length_required")
            return
        }
        // Only plain decimal digits: a list such as "5, 5" or a sign is a
        // malformed framing header, not a missing one (RFC 7230 §3.3.2).
        guard !lengthText.isEmpty, lengthText.allSatisfy(\.isASCIIDigitCharacter),
            let length = Int(lengthText)
        else {
            reject(connection, status: 400, reason: "malformed_content_length")
            return
        }
        guard length <= OTLPLogsParser.maximumPayloadBytes else {
            reject(connection, status: 413, reason: "payload_too_large")
            return
        }
        receiveBody(connection, id: id, body: bodyPrefix, length: length)
    }

    private func processBody(_ body: Data, connection: NWConnection) {
        do {
            let parsed = try OTLPLogsParser.parse(body)
            mutateDiagnostics {
                $0.acceptedRequests += 1
                $0.acceptedEvents += parsed.events.count
                $0.lastSuccessfulObservation = Date()
                $0.lastError = nil
            }
            if !parsed.events.isEmpty {
                Task { await sink(parsed.events) }
            }
            respond(connection, status: 200)
        } catch {
            mutateDiagnostics {
                $0.parserErrors += 1
                $0.lastError = "malformed_protobuf"
            }
            reject(connection, status: 400, reason: "malformed_protobuf")
        }
    }

    /// Compares the presented credential with the expected one in time that
    /// depends only on the longer input's length, never on where the first
    /// differing byte sits, so response timing cannot be used to guess the
    /// bearer token byte by byte.
    static func constantTimeEquals(_ presented: String, _ expected: String) -> Bool {
        let lhs = Array(presented.utf8)
        let rhs = Array(expected.utf8)
        var difference = lhs.count ^ rhs.count
        for index in 0..<max(lhs.count, rhs.count) {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            difference |= Int(left ^ right)
        }
        return difference == 0
    }

    private func reject(_ connection: NWConnection, status: Int, reason: String) {
        mutateDiagnostics {
            $0.rejectedRequests += 1
            $0.lastError = reason
        }
        respond(connection, status: status)
    }

    private func respond(_ connection: NWConnection, status: Int) {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 404: reason = "Not Found"
        case 411: reason = "Length Required"
        case 413: reason = "Payload Too Large"
        case 415: reason = "Unsupported Media Type"
        case 431: reason = "Request Header Fields Too Large"
        default: reason = "Error"
        }
        let response = Data(
            "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/x-protobuf\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
        connection.send(
            content: response,
            completion: .contentProcessed { _ in
                connection.cancel()
            })
    }

    private func mutateDiagnostics(_ body: (inout OTLPReceiverDiagnostics) -> Void) {
        lock.lock()
        body(&diagnostics)
        lock.unlock()
    }
}

/// Request line and headers only. The body is read separately, and only
/// once the headers have been accepted.
private struct HTTPRequestHead {
    enum ParseResult {
        case incomplete
        case malformed
        case complete(HTTPRequestHead, bodyPrefix: Data)

        var isDecided: Bool {
            if case .incomplete = self { return false }
            return true
        }
    }

    var method: String
    var path: String
    var headers: [String: String]

    /// `offset` is how many bytes an earlier call already scanned without a
    /// match. The scan backs up by one byte less than the separator, which
    /// may straddle the old end, so each byte is searched about once.
    static func parse(_ data: Data, resumingAt offset: Int = 0) -> ParseResult {
        let separator = Data("\r\n\r\n".utf8)
        let resume = max(0, min(offset, data.count) - (separator.count - 1))
        let start = data.index(data.startIndex, offsetBy: resume)
        guard let range = data.range(of: separator, in: start..<data.endIndex) else {
            return .incomplete
        }
        guard
            let header = String(
                data: data.subdata(in: data.startIndex..<range.lowerBound),
                encoding: .utf8)
        else {
            return .malformed
        }
        let lines = header.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return .malformed }
        let requestParts = requestLine.split(separator: " ")
        guard requestParts.count == 3 else { return .malformed }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .malformed }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // A repeated Content-Length is ambiguous framing (RFC 7230
            // §3.3.2): rejected outright instead of letting the last one win.
            if name == "content-length", headers[name] != nil { return .malformed }
            headers[name] = value
        }
        return .complete(
            HTTPRequestHead(
                method: String(requestParts[0]),
                path: String(requestParts[1]),
                headers: headers),
            bodyPrefix: data.subdata(in: range.upperBound..<data.endIndex))
    }
}

private extension Character {
    var isASCIIDigitCharacter: Bool { ("0"..."9").contains(self) }
}
