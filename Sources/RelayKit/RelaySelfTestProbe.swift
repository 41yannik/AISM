import Darwin
import Foundation

/// Content-free health probe for relay invocations and the onboarding wizard.
public enum RelaySelfTestProbe {
    public enum Failure: String, Error, CaseIterable {
        case socketCreationFailed = "socket_creation_failed"
        case socketPathTooLong = "socket_path_too_long"
        case connectionFailed = "connection_failed"
        case writeFailed = "write_failed"
        case timeout
        case responseTooLarge = "response_too_large"
        case invalidResponse = "invalid_response"
        case nonceMismatch = "nonce_mismatch"
    }

    private struct Response: Decodable {
        let type: String
        let nonce: String
        let ok: Bool
    }

    private static let maximumResponseBytes = 1_024

    /// Checks the listener without reading hook input or sending an event.
    public static func isListening(socketPath: String, budget: TimeInterval = 0.05) -> Bool {
        guard budget > 0 else { return false }
        if case .success = run(socketPath: socketPath, nonce: UUID().uuidString, budget: budget) {
            return true
        }
        return false
    }

    public static func run(
        socketPath: String,
        nonce: String,
        budget: TimeInterval
    ) -> Result<String, Failure> {
        exchange(socketPath: socketPath, nonce: nonce, budget: budget) { _ in nonce }
    }

    static func listenerProcess(socketPath: String) -> ListenerProcess? {
        let response = exchange(socketPath: socketPath, nonce: UUID().uuidString, budget: 0.05) { fd -> ListenerProcess? in
            var pid: pid_t = 0
            var length = socklen_t(MemoryLayout<pid_t>.size)
            guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0,
                pid > 0, let start = ProcessInspector.startTimeMicros(of: pid)
            else { return nil }
            return ListenerProcess(pid: pid, start: start)
        }
        return try? response.get()
    }

    struct ListenerProcess {
        let pid: pid_t
        let start: Int64

        var isAlive: Bool { ProcessInspector.startTimeMicros(of: pid) == start }
    }

    private static func exchange<ResponseValue>(
        socketPath: String,
        nonce: String,
        budget: TimeInterval,
        onConnect: (Int32) -> ResponseValue
    ) -> Result<ResponseValue, Failure> {
        guard budget > 0, !nonce.isEmpty,
            let request = try? JSONSerialization.data(
                withJSONObject: ["type": "healthProbe", "nonce": nonce],
                options: [.sortedKeys])
        else { return .failure(.invalidResponse) }

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return .failure(.socketCreationFailed) }
        defer { close(descriptor) }

        var noSignal: Int32 = 1
        setsockopt(
            descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSignal,
            socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(descriptor, F_GETFL, 0)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
            return .failure(.socketCreationFailed)
        }
        let deadline = MonotonicDeadline(budget: budget)

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard !socketPath.utf8.contains(0),
            socketPath.utf8.count < MemoryLayout.size(ofValue: address.sun_path)
        else {
            return .failure(.socketPathTooLong)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            socketPath.utf8CString.withUnsafeBytes { source in
                target.copyBytes(from: source.prefix(target.count))
            }
        }
        let addressSize = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, addressSize)
            }
        }
        if connected != 0 {
            guard errno == EINPROGRESS else { return .failure(.connectionFailed) }
            if case .failure(let failure) = wait(
                descriptor: descriptor, events: Int16(POLLOUT), deadline: deadline
            ) {
                return .failure(failure)
            }
            var socketError: Int32 = 0
            var socketErrorSize = socklen_t(MemoryLayout<Int32>.size)
            guard
                getsockopt(
                    descriptor, SOL_SOCKET, SO_ERROR, &socketError, &socketErrorSize) == 0,
                socketError == 0
            else { return .failure(.connectionFailed) }
        }

        // The server can close immediately after its reply. Darwin then
        // rejects LOCAL_PEERPID with ENOTCONN. Capture the connected peer
        // now and expose it only after the nonce check succeeds.
        let connectedPeer = onConnect(descriptor)
        var payload = request
        payload.append(0x0A)
        let wroteRequest = payload.withUnsafeBytes { bytes -> Bool in
            guard let base = bytes.baseAddress else { return false }
            var offset = 0
            while offset < bytes.count {
                let count = write(
                    descriptor, base.advanced(by: offset), bytes.count - offset)
                if count > 0 {
                    offset += count
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    guard
                        case .success = wait(
                            descriptor: descriptor,
                            events: Int16(POLLOUT),
                            deadline: deadline)
                    else { return false }
                } else {
                    return false
                }
            }
            return true
        }
        guard wroteRequest else {
            return deadline.isExpired ? .failure(.timeout) : .failure(.writeFailed)
        }

        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 256)
        var foundNewline = false
        while response.count <= maximumResponseBytes {
            if case .failure(let failure) = wait(
                descriptor: descriptor, events: Int16(POLLIN), deadline: deadline
            ) {
                return .failure(failure)
            }
            let count = read(descriptor, &chunk, chunk.count)
            if count > 0 {
                response.append(contentsOf: chunk[0..<count])
                if let newline = response.firstIndex(of: 0x0A) {
                    response = response.prefix(upTo: newline)
                    foundNewline = true
                    break
                }
            } else if count == 0 {
                break
            } else if errno != EAGAIN && errno != EWOULDBLOCK {
                return .failure(.connectionFailed)
            }
        }
        guard response.count <= maximumResponseBytes else {
            return .failure(.responseTooLarge)
        }
        guard foundNewline,
            let decoded = try? JSONDecoder().decode(Response.self, from: response),
            decoded.type == "healthProbeResult",
            decoded.ok
        else { return .failure(.invalidResponse) }
        guard decoded.nonce == nonce else { return .failure(.nonceMismatch) }
        return .success(connectedPeer)
    }

    private static func wait(
        descriptor: Int32,
        events: Int16,
        deadline: MonotonicDeadline
    ) -> Result<Void, Failure> {
        let remaining = deadline.remaining
        guard remaining > 0 else { return .failure(.timeout) }
        var state = pollfd(fd: descriptor, events: events, revents: 0)
        let milliseconds = Int32(
            min(Double(Int32.max), ceil(remaining * 1_000)))
        let result = poll(&state, 1, max(1, milliseconds))
        if result == 0 { return .failure(.timeout) }
        guard result > 0 else { return .failure(.connectionFailed) }
        if state.revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0,
            state.revents & events == 0
        {
            return .failure(.connectionFailed)
        }
        return .success(())
    }
}
