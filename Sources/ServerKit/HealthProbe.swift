import Foundation
import Darwin

/// A bounded, content-free request that proves the local receiver can accept
/// and answer a connection. Probe frames are deliberately separate from the
/// provider event contract and never enter the ingestion queue.
public struct HealthProbeFrame: Codable, Equatable, Sendable {
    public let type: String
    public let nonce: String

    public init(nonce: String) {
        self.type = "healthProbe"
        self.nonce = nonce
    }
}

public struct HealthProbeResultFrame: Codable, Equatable, Sendable {
    public let type: String
    public let nonce: String
    public let ok: Bool

    public init(nonce: String) {
        self.type = "healthProbeResult"
        self.nonce = nonce
        self.ok = true
    }
}

public enum HealthProbeFailure: String, Error, Codable, Equatable, Sendable {
    case socketCreationFailed = "socket_creation_failed"
    case socketPathTooLong = "socket_path_too_long"
    case connectionFailed = "connection_failed"
    case writeFailed = "write_failed"
    case timeout
    case responseTooLarge = "response_too_large"
    case invalidResponse = "invalid_response"
    case nonceMismatch = "nonce_mismatch"
}

enum HealthProbeProtocol {
    static let maximumNonceBytes = 128
    static let maximumResponseBytes = 1_024

    static func responseData(for data: Data) -> Data? {
        guard data.count <= maximumResponseBytes,
            let request = try? JSONDecoder().decode(HealthProbeFrame.self, from: data),
            request.type == "healthProbe",
            !request.nonce.isEmpty,
            request.nonce.utf8.count <= maximumNonceBytes,
            let encoded = try? JSONEncoder().encode(HealthProbeResultFrame(nonce: request.nonce))
        else { return nil }
        return encoded + Data([0x0A])
    }
}

/// Synchronous one-shot probe with one hard deadline across connect, write and
/// response. It performs no network access: only the supplied Unix socket is
/// contacted.
public enum HealthProbeClient {
    public static func run(
        socketPath: String,
        nonce: String = UUID().uuidString,
        timeout: TimeInterval = 1
    ) -> Result<HealthProbeResultFrame, HealthProbeFailure> {
        guard !nonce.isEmpty, nonce.utf8.count <= HealthProbeProtocol.maximumNonceBytes,
            let request = try? JSONEncoder().encode(HealthProbeFrame(nonce: nonce))
        else { return .failure(.invalidResponse) }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .failure(.socketCreationFailed) }
        defer { close(fd) }

        var noSigpipe: Int32 = 1
        setsockopt(
            fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe,
            socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let absoluteDeadline = monotonicNow() + max(0.01, timeout)

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard socketPath.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
            return .failure(.socketPathTooLong)
        }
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
        if connected != 0 {
            guard errno == EINPROGRESS else { return .failure(.connectionFailed) }
            switch wait(fd: fd, events: Int16(POLLOUT), until: absoluteDeadline) {
            case .failure(let error): return .failure(error)
            case .success: break
            }
            var socketError: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length)
            guard socketError == 0 else { return .failure(.connectionFailed) }
        }

        var payload = request
        payload.append(0x0A)
        let didWrite = payload.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < raw.count {
                let count = write(fd, base.advanced(by: offset), raw.count - offset)
                if count > 0 {
                    offset += count
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    guard
                        case .success = wait(
                            fd: fd, events: Int16(POLLOUT), until: absoluteDeadline)
                    else { return false }
                } else {
                    return false
                }
            }
            return true
        }
        guard didWrite else {
            return monotonicNow() >= absoluteDeadline ? .failure(.timeout) : .failure(.writeFailed)
        }

        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 256)
        while response.count <= HealthProbeProtocol.maximumResponseBytes {
            switch wait(fd: fd, events: Int16(POLLIN), until: absoluteDeadline) {
            case .failure(let error): return .failure(error)
            case .success: break
            }
            let count = read(fd, &chunk, chunk.count)
            if count > 0 {
                response.append(contentsOf: chunk[0..<count])
                if let newline = response.firstIndex(of: 0x0A) {
                    response = response.prefix(upTo: newline)
                    break
                }
            } else if count == 0 {
                break
            } else if errno != EAGAIN && errno != EWOULDBLOCK {
                return .failure(.invalidResponse)
            }
        }
        guard response.count <= HealthProbeProtocol.maximumResponseBytes else {
            return .failure(.responseTooLarge)
        }
        return validate(response: response, expectedNonce: nonce)
    }

    static func validate(
        response: Data,
        expectedNonce: String
    ) -> Result<HealthProbeResultFrame, HealthProbeFailure> {
        guard let result = try? JSONDecoder().decode(HealthProbeResultFrame.self, from: response),
            result.type == "healthProbeResult", result.ok
        else {
            return .failure(.invalidResponse)
        }
        guard result.nonce == expectedNonce else { return .failure(.nonceMismatch) }
        return .success(result)
    }

    private static func wait(
        fd: Int32,
        events: Int16,
        until deadline: TimeInterval
    ) -> Result<Void, HealthProbeFailure> {
        let remaining = deadline - monotonicNow()
        guard remaining > 0 else { return .failure(.timeout) }
        var descriptor = pollfd(fd: fd, events: events, revents: 0)
        let milliseconds = Int32(min(Double(Int32.max), ceil(remaining * 1_000)))
        let result = poll(&descriptor, 1, max(1, milliseconds))
        if result == 0 { return .failure(.timeout) }
        guard result > 0 else { return .failure(.connectionFailed) }
        if descriptor.revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0,
            descriptor.revents & events == 0
        {
            return .failure(.connectionFailed)
        }
        return .success(())
    }

    private static func monotonicNow() -> TimeInterval {
        var value = timespec()
        clock_gettime(CLOCK_MONOTONIC, &value)
        return TimeInterval(value.tv_sec) + TimeInterval(value.tv_nsec) / 1_000_000_000
    }
}
