import Foundation
import Network

/// Why a browser sign-in ended without a code.
public enum OAuthLoopbackFailure: Equatable, Sendable {
    /// The listener could not be opened or failed while open.
    case listenerFailed
    /// The one request was not `GET /callback` with the expected `state` and a `code`.
    case wrongRequest
    /// The request head did not end within `OAuthLoopbackListener.maximumHeadBytes`.
    case requestTooLarge
    /// The connection closed before the request head was complete.
    case incompleteRequest
}

/// How a pending browser sign-in ended.
public enum OAuthLoopbackResult: Equatable, Sendable {
    case code(String)
    case failed(OAuthLoopbackFailure)
    case expired
    case cancelled
}

/// One pending sign-in as the account model sees it: the port the browser
/// is sent back to, the outcome once it is known, and a cancel.
public struct OAuthLoopbackHandle: Sendable {
    public let port: UInt16
    public let result: @Sendable () async -> OAuthLoopbackResult
    public let cancel: @Sendable () -> Void

    public init(
        port: UInt16, result: @escaping @Sendable () async -> OAuthLoopbackResult,
        cancel: @escaping @Sendable () -> Void
    ) {
        self.port = port
        self.result = result
        self.cancel = cancel
    }
}

/// The one-shot OAuth callback listener (ADR-021 amended decision 4). It is
/// bound to 127.0.0.1 on a port the system picks and serves exactly one
/// request: the first request head that arrives on any connection, read up to
/// `maximumHeadBytes` and never its body. Every other connection is cancelled
/// unread, and the listener stops once that request arrives. Only `GET
/// /callback` with the expected `state` and a `code` yields the code;
/// anything else ends the sign-in as failed. Nothing from the request is
/// logged or kept beyond the code.
public final class OAuthLoopbackListener: @unchecked Sendable {
    /// The OpenRouter code lifetime; the listener stays open no longer.
    public static let lifetime: TimeInterval = 600
    public static let maximumHeadBytes = 8 * 1_024

    public static let successPage =
        "<!doctype html><html lang=\"de\"><meta charset=\"utf-8\"><title>AI Session Monitor</title>"
        + "<p>Anmeldung abgeschlossen. Dieses Fenster kann geschlossen werden.</p></html>"
    public static let failurePage =
        "<!doctype html><html lang=\"de\"><meta charset=\"utf-8\"><title>AI Session Monitor</title>"
        + "<p>Anmeldung fehlgeschlagen. Bitte die Anmeldung in AI Session Monitor neu starten.</p></html>"

    /// Opens a listener for one pending flow and returns once it is ready, or
    /// nil if it cannot be opened. `sleep` is the clock of the lifetime.
    public static func start(
        expectedState: String,
        lifetime: TimeInterval = OAuthLoopbackListener.lifetime,
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { seconds in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) async -> OAuthLoopbackHandle? {
        let listener = OAuthLoopbackListener(expectedState: expectedState)
        guard let port = await listener.open() else { return nil }
        listener.startClock(lifetime: lifetime, sleep: sleep)
        return OAuthLoopbackHandle(
            port: port, result: { await listener.result() }, cancel: { listener.cancel() })
    }

    private let expectedState: String
    private let queue = DispatchQueue(label: "de.yannik.aism.oauth-callback")
    // Everything below is touched on `queue` only.
    private var listener: NWListener?
    private var opening: CheckedContinuation<UInt16?, Never>?
    /// Cancels the connection that carries the one request.
    private var claimedCancel: (() -> Void)?
    /// Cancels each connection that has not delivered a byte yet.
    private var others: [ObjectIdentifier: () -> Void] = [:]
    private var claimed: ObjectIdentifier?
    private var outcome: OAuthLoopbackResult?
    private var waiters: [CheckedContinuation<OAuthLoopbackResult, Never>] = []
    private var clock: Task<Void, Never>?

    private init(expectedState: String) {
        self.expectedState = expectedState
    }

    private func open() async -> UInt16? {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host("127.0.0.1"), port: .any)
        guard let listener = try? NWListener(using: parameters) else { return nil }
        return await withCheckedContinuation { opened in
            queue.async { self.install(listener, opened: opened) }
        }
    }

    private func install(_ listener: NWListener, opened: CheckedContinuation<UInt16?, Never>) {
        opening = opened
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.stateUpdateHandler = { [weak self] state in
            self?.listenerChanged(to: state, port: listener.port?.rawValue)
        }
        listener.start(queue: queue)
    }

    private func listenerChanged(to state: NWListener.State, port: UInt16?) {
        switch state {
        case .ready:
            opening?.resume(returning: port)
            opening = nil
        case .failed, .waiting:
            if let opening {
                self.opening = nil
                listener?.cancel()
                listener = nil
                opening.resume(returning: nil)
            } else {
                finish(.failed(.listenerFailed))
            }
        case .cancelled:
            opening?.resume(returning: nil)
            opening = nil
        default:
            break
        }
    }

    private func startClock(lifetime: TimeInterval, sleep: @escaping @Sendable (TimeInterval) async -> Void) {
        let clock = Task { [weak self] in
            await sleep(lifetime)
            guard !Task.isCancelled else { return }
            self?.queue.async { self?.finish(.expired) }
        }
        queue.async {
            if self.outcome == nil { self.clock = clock } else { clock.cancel() }
        }
    }

    private func result() async -> OAuthLoopbackResult {
        await withCheckedContinuation { waiter in
            queue.async {
                if let outcome = self.outcome { waiter.resume(returning: outcome) } else { self.waiters.append(waiter) }
            }
        }
    }

    private func cancel() {
        queue.async { self.finish(.cancelled) }
    }

    private func accept(_ connection: NWConnection) {
        guard outcome == nil, claimed == nil else {
            connection.cancel()
            return
        }
        let id = ObjectIdentifier(connection)
        others[id] = { connection.cancel() }
        connection.start(queue: queue)
        receiveHead(connection, accumulated: Data())
    }

    /// Reads the head of the one request, never more than `maximumHeadBytes`.
    /// The first connection that delivers a byte becomes the request; the
    /// listener stops and every other connection is cancelled unread.
    private func receiveHead(_ connection: NWConnection, accumulated: Data) {
        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: max(1, Self.maximumHeadBytes - accumulated.count)
        ) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            let id = ObjectIdentifier(connection)
            guard self.outcome == nil, self.claimed == nil || self.claimed == id else {
                connection.cancel()
                return
            }
            guard let data, !data.isEmpty else {
                if self.claimed == id {
                    self.finish(.failed(.incompleteRequest), answering: connection)
                } else if isComplete || error != nil {
                    // Sent nothing: not the request.
                    self.others[id] = nil
                    connection.cancel()
                } else {
                    self.receiveHead(connection, accumulated: accumulated)
                }
                return
            }
            if self.claimed == nil { self.claim(id) }
            var head = accumulated
            head.append(data)
            if let end = head.range(of: Data("\r\n\r\n".utf8)) {
                let code = self.callbackCode(in: head.subdata(in: head.startIndex..<end.lowerBound))
                self.finish(code.map(OAuthLoopbackResult.code) ?? .failed(.wrongRequest), answering: connection)
            } else if head.count >= Self.maximumHeadBytes {
                self.finish(.failed(.requestTooLarge), answering: connection)
            } else if isComplete || error != nil {
                self.finish(.failed(.incompleteRequest), answering: connection)
            } else {
                self.receiveHead(connection, accumulated: head)
            }
        }
    }

    private func claim(_ id: ObjectIdentifier) {
        claimed = id
        listener?.cancel()
        listener = nil
        claimedCancel = others.removeValue(forKey: id)
        let unread = others.values
        others = [:]
        unread.forEach { $0() }
    }

    /// The code if the request line is `GET <target> HTTP/1.x` and the target
    /// passes the PKCE callback parser.
    private func callbackCode(in head: Data) -> String? {
        let line = head.split(separator: UInt8(ascii: "\r"), maxSplits: 1).first ?? head[...]
        guard let text = String(data: Data(line), encoding: .utf8) else { return nil }
        let parts = text.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "GET", parts[2].hasPrefix("HTTP/1.") else { return nil }
        return OpenRouterPKCE.callbackCode(target: String(parts[1]), expectedState: expectedState)
    }

    private func finish(_ result: OAuthLoopbackResult, answering connection: NWConnection) {
        guard outcome == nil else { return }
        let succeeded: Bool
        if case .code = result { succeeded = true } else { succeeded = false }
        let page = Data((succeeded ? Self.successPage : Self.failurePage).utf8)
        let head =
            "HTTP/1.1 \(succeeded ? "200 OK" : "400 Bad Request")\r\n"
            + "Content-Type: text/html; charset=utf-8\r\nContent-Length: \(page.count)\r\n"
            + "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        // The page's send closes this connection, not `finish`.
        claimedCancel = nil
        connection.send(
            content: Data(head.utf8) + page,
            completion: .contentProcessed { _ in connection.cancel() })
        finish(result)
    }

    private func finish(_ result: OAuthLoopbackResult) {
        guard outcome == nil else { return }
        outcome = result
        clock?.cancel()
        clock = nil
        listener?.cancel()
        listener = nil
        claimedCancel?()
        claimedCancel = nil
        let unread = others.values
        others = [:]
        unread.forEach { $0() }
        let waiting = waiters
        waiters = []
        waiting.forEach { $0.resume(returning: result) }
    }
}
